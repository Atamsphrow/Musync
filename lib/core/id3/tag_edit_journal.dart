/// L'historique durable des modifications en lot : titres et artistes
/// nettoyés, pochettes intégrées. Il survit à la fermeture de Musync, donc
/// un lot peut être annulé des jours plus tard (Paramètres › Historique).
///
/// Séparé de [TagBackupStore] : celui-ci garde l'en-tête entier de cent
/// écritures de paroles, et un lot de mille titres les chasserait toutes.
/// Ici, seulement les anciennes valeurs — quelques octets par morceau.
///
/// Un fichier par lot, une ligne JSON par morceau, ajoutée et écrite sur le
/// disque AVANT de toucher au morceau : Musync arrêté en plein lot, tout ce
/// qui a été écrit reste annulable.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/utils/swap_file.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Ce qu'un lot a modifié.
enum TagEditKind { titles, covers }

/// Une modification, avec ce qu'il faut pour revenir en arrière.
@immutable
class TagEdit {
  final int songId;
  final String filePath;

  /// Les valeurs d'avant ; vide : le champ n'existait pas ; null : ce champ
  /// n'a pas été modifié.
  final String? oldTitle;
  final String? oldArtist;

  /// Les valeurs écrites : l'annulation ne touche qu'un champ qui les porte
  /// encore, jamais une correction faite depuis.
  final String? newTitle;
  final String? newArtist;

  /// L'empreinte de la pochette intégrée (voir [coverFingerprint]). Le
  /// morceau n'en avait pas avant.
  final String? cover;

  const TagEdit({
    required this.songId,
    required this.filePath,
    this.oldTitle,
    this.oldArtist,
    this.newTitle,
    this.newArtist,
    this.cover,
  });

  Map<String, Object?> toJson() => {
    'id': songId,
    'path': filePath,
    if (oldTitle != null) 'oldTitle': oldTitle,
    if (oldArtist != null) 'oldArtist': oldArtist,
    if (newTitle != null) 'newTitle': newTitle,
    if (newArtist != null) 'newArtist': newArtist,
    if (cover != null) 'cover': cover,
  };

  static TagEdit? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    final id = raw['id'];
    if (path is! String || id is! int) return null;
    String? text(String key) => raw[key] is String ? raw[key] as String : null;
    return TagEdit(
      songId: id,
      filePath: path,
      oldTitle: text('oldTitle'),
      oldArtist: text('oldArtist'),
      newTitle: text('newTitle'),
      newArtist: text('newArtist'),
      cover: text('cover'),
    );
  }
}

/// Un lot : tout ce qu'un appui sur « Corriger » ou « Intégrer » a écrit.
@immutable
class TagEditBatch {
  final String id;
  final TagEditKind kind;
  final DateTime date;
  final List<TagEdit> edits;

  const TagEditBatch({
    required this.id,
    required this.kind,
    required this.date,
    required this.edits,
  });
}

/// Taille et empreinte FNV-1a de [bytes] : assez pour reconnaître la
/// pochette que Musync a mise.
String coverFingerprint(Uint8List bytes) {
  var hash = 0x811c9dc5;
  for (final byte in bytes) {
    hash = ((hash ^ byte) * 0x01000193) & 0xFFFFFFFF;
  }
  return '${bytes.length}-${hash.toRadixString(16)}';
}

class TagEditJournal {
  /// Overridable so tests do not need `path_provider`.
  final Directory? root;

  TagEditJournal({this.root});

  /// Les lots gardés ; les plus anciens partent.
  static const int maxBatches = 50;

  static const String _extension = '.jsonl';

  Future<Directory> _dir() async {
    final base = root ?? await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'tag_edits'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _file(String batchId) async =>
      File(p.join((await _dir()).path, '$batchId$_extension'));

  /// L'identifiant d'un nouveau lot : sa date et son genre. Rien n'est créé
  /// avant le premier [add].
  String newBatchId(TagEditKind kind) =>
      '${DateTime.now().microsecondsSinceEpoch}_${kind.name}';

  /// Enregistre [edit] avant son écriture. Lève une exception si c'est
  /// impossible : le morceau ne doit alors pas être modifié.
  Future<void> add(String batchId, TagEdit edit) async {
    final file = await _file(batchId);
    final isNew = !await file.exists();
    await file.writeAsString(
      '${jsonEncode(edit.toJson())}\n',
      mode: FileMode.append,
      flush: true,
    );
    if (isNew) await _prune();
  }

  /// Retire des morceaux d'un lot : écriture qui a échoué, ou annulée. Un
  /// lot vide disparaît.
  Future<void> remove(String batchId, Set<String> paths) async {
    if (paths.isEmpty) return;
    try {
      final file = await _file(batchId);
      if (!await file.exists()) return;
      final rest = [
        for (final edit in await _read(file))
          if (!paths.contains(edit.filePath)) edit,
      ];
      if (rest.isEmpty) {
        await patiently(file.delete);
        return;
      }
      await AtomicFile.writeString(
        file,
        [for (final edit in rest) '${jsonEncode(edit.toJson())}\n'].join(),
      );
    } on FileSystemException catch (error) {
      // Sans danger : une annulation ne touche que les morceaux qui portent
      // encore les valeurs de Musync.
      DebugLog.instance.warning(
        'Sauvegarde',
        'Historique du lot non mis à jour',
        error: error,
      );
    }
  }

  /// Les lots, du plus récent au plus ancien. Vide si illisible.
  Future<List<TagEditBatch>> list() async {
    try {
      final batches = <TagEditBatch>[];
      for (final file in await _files()) {
        final batch = _describe(file, await _read(file));
        if (batch != null) batches.add(batch);
      }
      return batches;
    } on Exception catch (error) {
      DebugLog.instance.warning(
        'Sauvegarde',
        'Historique des lots illisible',
        error: error,
      );
      return const [];
    }
  }

  Future<TagEditBatch?> batch(String batchId) async {
    final file = await _file(batchId);
    if (!await file.exists()) return null;
    return _describe(file, await _read(file));
  }

  Future<void> clear() async {
    for (final file in await _files()) {
      await patiently(file.delete);
    }
  }

  static TagEditBatch? _describe(File file, List<TagEdit> edits) {
    final id = p.basenameWithoutExtension(file.path);
    final cut = id.indexOf('_');
    if (cut < 0 || edits.isEmpty) return null;
    final micros = int.tryParse(id.substring(0, cut));
    final kind = TagEditKind.values.asNameMap()[id.substring(cut + 1)];
    if (micros == null || kind == null) return null;
    return TagEditBatch(
      id: id,
      kind: kind,
      date: DateTime.fromMicrosecondsSinceEpoch(micros),
      edits: List.unmodifiable(edits),
    );
  }

  /// Newest first: the name starts with the date.
  Future<List<File>> _files() async {
    final files = [
      await for (final entity in (await _dir()).list())
        if (entity is File && entity.path.endsWith(_extension)) entity,
    ];
    files.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    return files;
  }

  static Future<List<TagEdit>> _read(File file) async {
    // Une dernière ligne coupée (arrêt en pleine écriture) est ignorée : son
    // morceau n'avait pas encore été touché. Octets tolérés pour la même
    // raison : elle peut s'arrêter au milieu d'un caractère accentué.
    final text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
    final edits = <TagEdit>[];
    for (final line in const LineSplitter().convert(text)) {
      try {
        final edit = TagEdit.fromJson(jsonDecode(line));
        if (edit != null) edits.add(edit);
      } on FormatException {
        continue;
      }
    }
    return edits;
  }

  Future<void> _prune() async {
    for (final file in (await _files()).skip(maxBatches)) {
      try {
        await file.delete();
      } on FileSystemException {
        // Only disk space; tried again at the next batch.
      }
    }
  }
}
