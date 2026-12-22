/// Écrire des tags sans risquer le fichier : autorisation système, travail
/// sur une copie, copie de contrôle à côté, remplacement atomique.
///
/// Partagé par les outils de l'assistant, le nettoyage des titres et les
/// pochettes : le même protocole partout.
library;

import 'dart:io';

import 'package:musync/core/utils/swap_file.dart';
import 'package:musync/core/id3/id3_writer.dart';
import 'package:musync/core/id3/tag_metadata.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/services/media_store.dart';
import 'package:musync/core/services/permission_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Écrit [metadata] dans le fichier [filePath] (son id MediaStore
/// [mediaStoreId]). Null en cas de succès, sinon le message à montrer —
/// le fichier d'origine est alors intact.
///
/// [askEachFile] : demander l'autorisation du système pour ce fichier (une
/// fenêtre par fichier sur Android 11+). Faux pour un lot, une fois
/// [ensureBatchWriteAccess] obtenu.
Future<String?> writeTagsSafely({
  required int mediaStoreId,
  required String filePath,
  required TrackMetadata metadata,
  bool askEachFile = true,
}) async {
  if (askEachFile) {
    final granted = await MediaStore.requestWriteAccess(
      mediaStoreId: mediaStoreId,
      path: filePath,
    );
    if (!granted) return 'Écriture refusée par le système.';
  }
  // Suffixe unique par exécution : deux écritures concurrentes sur le même
  // morceau ne partagent pas leurs fichiers temporaires.
  final stamp = DateTime.now().microsecondsSinceEpoch;
  File? workFile;
  File? stage;
  try {
    final cacheDir = await getTemporaryDirectory();
    final workPath = p.join(cacheDir.path, 'tag_${mediaStoreId}_$stamp.tmp');
    workFile = File(workPath);
    if (await workFile.exists()) await workFile.delete();
    await File(filePath).copy(workPath);

    try {
      await Id3Writer.writeMetadata(workPath, metadata);
    } on Id3WriteException catch (e) {
      return e.message;
    }

    final target = File(filePath);
    stage = File('${target.path}.musync.$stamp.tmp');
    if (await stage.exists()) await stage.delete();
    await workFile.copy(stage.path);
    if (!await sameFileBytes(workFile, stage)) {
      return 'Copie incomplète : fichier original préservé.';
    }
    await swapInto(stage, target.path);

    await MediaStore.rescan(target.path);
    return null;
  } catch (e) {
    DebugLog.instance.warning(
      'Tags',
      'Écriture des tags impossible pour $filePath',
      error: e,
    );
    return 'Écriture impossible — fichier intact.';
  } finally {
    // Tout échec laissait sinon un .tmp orphelin dans le cache ou à côté
    // du morceau. Après succès les deux ont déjà disparu.
    for (final f in [workFile, stage]) {
      try {
        if (f != null && await f.exists()) await f.delete();
      } catch (_) {}
    }
  }
}

/// L'accès en écriture pour tout un lot, demandé une seule fois : l'accès
/// à tous les fichiers (Android 11+), comme pour les paroles en lot — sans
/// lui, chaque fichier ouvrirait sa propre fenêtre système.
Future<bool> ensureBatchWriteAccess() async {
  if (await PermissionService.hasWriteAccess()) return true;
  return await PermissionService.requestWriteAccess() ==
      PermissionOutcome.granted;
}

/// Le message quand [ensureBatchWriteAccess] a été refusé.
const String kBatchWriteDenied =
    'Musync a besoin de l’accès à tous les fichiers pour modifier plusieurs '
    'morceaux d’un coup.';

/// Vrai quand [a] et [b] ont exactement les mêmes octets.
Future<bool> sameFileBytes(File a, File b) async {
  if (await a.length() != await b.length()) return false;
  final first = await a.open(mode: FileMode.read);
  try {
    final second = await b.open(mode: FileMode.read);
    try {
      while (true) {
        final left = await first.read(256 * 1024);
        final right = await second.read(256 * 1024);
        if (left.length != right.length) return false;
        if (left.isEmpty) return true;
        for (var i = 0; i < left.length; i++) {
          if (left[i] != right[i]) return false;
        }
      }
    } finally {
      await second.close();
    }
  } finally {
    await first.close();
  }
}
