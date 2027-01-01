/// Le texte des paroles de chaque morceau, plié pour la recherche.
///
/// Sert à retrouver un morceau quand on a oublié son titre et son artiste
/// mais qu'on se souvient d'un vers. Gardé à part du cache des statuts :
/// ce dernier est lu au démarrage et doit rester petit, alors que celui-ci
/// pèse quelques mégaoctets et n'est utile que lorsqu'on cherche.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/utils/text_search.dart';
import 'package:path_provider/path_provider.dart';

/// Les paroles d'un morceau telles que la recherche les voit.
class LyricsTextEntry {
  /// Date de modification du fichier lu (ms) : un fichier modifié depuis
  /// est relu.
  final int mtime;

  /// Les lignes d'origine, sans balises de temps, pour l'extrait affiché.
  final List<String> lines;

  /// Toutes les lignes pliées puis jointes par une espace, pour qu'un vers
  /// à cheval sur deux lignes se retrouve aussi.
  final String folded;

  const LyricsTextEntry({
    required this.mtime,
    required this.lines,
    required this.folded,
  });

  factory LyricsTextEntry.fromLines(int mtime, List<String> lines) =>
      LyricsTextEntry(mtime: mtime, lines: lines, folded: foldLines(lines));

  /// Le pliage de [lines] : celui de [foldLyricsForSearch], lignes vides
  /// écartées, jointes par une espace.
  static String foldLines(List<String> lines) => [
    for (final line in lines) foldLyricsForSearch(line),
  ].where((l) => l.isNotEmpty).join(' ');
}

final RegExp _notWordChar = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Plie un texte de paroles ou une requête : minuscules, sans accents, et
/// toute ponctuation (apostrophes droites ou courbes comprises) réduite à
/// une espace. « J’ai dit » et « j'ai  dit » donnent tous deux « j ai dit ».
String foldLyricsForSearch(String text) =>
    foldForSearch(text).replaceAll(_notWordChar, ' ').trim();

final RegExp _lrcTimeTag = RegExp(r'[\[<]\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?[\]>]');
final RegExp _lrcMetaLine = RegExp(r'^\s*\[[a-zA-Z#]+:[^\]]*\]\s*$');

/// Les lignes de texte des paroles de [lyrics] : celles de la version
/// synchronisée quand il y en a une, sinon le texte simple, débarrassé des
/// balises LRC qu'on y trouve souvent (`[01:02.30]`, `<01:02.30>`,
/// `[ar:…]`).
List<String> lyricsSearchLines(LyricsPair lyrics) {
  final synced = lyrics.synced;
  final raw = synced != null && synced.lines.isNotEmpty
      ? [for (final line in synced.lines) line.text]
      : (lyrics.unsynced?.text ?? '').split(RegExp(r'\r?\n'));
  return [
    for (final line in raw)
      if (!_lrcMetaLine.hasMatch(line))
        line.replaceAll(_lrcTimeTag, ' ').replaceAll(RegExp(r'\s+'), ' ').trim(),
  ].where((l) => l.isNotEmpty).toList(growable: false);
}

/// L'extrait à montrer pour une recherche [foldedQuery] (déjà pliée) dans
/// [lines] : la ligne qui contient la requête, ou les deux lignes qu'elle
/// enjambe. Null si la requête n'y est pas.
String? lyricsSnippet(List<String> lines, String foldedQuery) {
  if (foldedQuery.isEmpty) return null;
  final kept = <({String original, String folded})>[
    for (final line in lines)
      if (foldLyricsForSearch(line) case final f when f.isNotEmpty)
        (original: line.trim(), folded: f),
  ];
  for (final line in kept) {
    if (line.folded.contains(foldedQuery)) return line.original;
  }
  final joined = kept.map((l) => l.folded).join(' ');
  final at = joined.indexOf(foldedQuery);
  if (at < 0) return null;
  var start = 0;
  for (var i = 0; i < kept.length; i++) {
    final end = start + kept[i].folded.length;
    if (at < end) {
      return i + 1 < kept.length
          ? '${kept[i].original} / ${kept[i + 1].original}'
          : kept[i].original;
    }
    start = end + 1;
  }
  return null;
}

/// L'index, tenu à jour par date de modification et gardé sur disque.
class LyricsTextIndex {
  LyricsTextIndex({
    Future<File> Function()? cacheFile,
    Future<LyricsPair> Function(String path)? readLyrics,
    Future<int?> Function(String path)? mtimeOf,
  }) : _cacheFileOf = cacheFile ?? _defaultCacheFile,
       _readLyrics = readLyrics ?? Id3Reader.readLyricsFrames,
       _mtimeOf = mtimeOf ?? _defaultMtime;

  static const String fileName = 'lyrics_text_index.json';
  static const int _schemaVersion = 1;

  /// Comme le scanner des statuts : quelques lectures à la fois.
  static const int _concurrency = 8;

  final Future<File> Function() _cacheFileOf;
  final Future<LyricsPair> Function(String path) _readLyrics;
  final Future<int?> Function(String path) _mtimeOf;

  final Map<String, LyricsTextEntry> _entries = {};
  bool _loaded = false;
  bool _dirty = false;

  /// Une mise à jour à la fois : deux balayages simultanés se
  /// marcheraient dessus.
  Future<void> _tail = Future.value();

  static Future<File> _defaultCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  static Future<int?> _defaultMtime(String path) async {
    try {
      return (await File(path).lastModified()).millisecondsSinceEpoch;
    } on FileSystemException {
      return null;
    }
  }

  /// Met l'index à jour pour [paths] (les morceaux qui ont des paroles)
  /// et le rend. Les fichiers inchangés ne sont pas relus ; ceux qui ne
  /// sont plus dans [paths] sont oubliés.
  Future<Map<String, LyricsTextEntry>> refresh(Iterable<String> paths) {
    final wanted = paths.toSet();
    final run = _tail.then((_) => _refresh(wanted));
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<Map<String, LyricsTextEntry>> _refresh(Set<String> wanted) async {
    await _restore();

    final before = _entries.length;
    _entries.removeWhere((path, _) => !wanted.contains(path));
    if (_entries.length != before) _dirty = true;

    final all = wanted.toList(growable: false);
    for (var i = 0; i < all.length; i += _concurrency) {
      final end = (i + _concurrency).clamp(0, all.length);
      await Future.wait([for (final p in all.sublist(i, end)) _update(p)]);
    }

    await _persist();
    return Map.unmodifiable(_entries);
  }

  Future<void> _update(String path) async {
    final mtime = await _mtimeOf(path);
    if (mtime == null) {
      if (_entries.remove(path) != null) _dirty = true;
      return;
    }
    if (_entries[path]?.mtime == mtime) return;
    try {
      final lines = lyricsSearchLines(await _readLyrics(path));
      _entries[path] = LyricsTextEntry.fromLines(mtime, lines);
      _dirty = true;
    } on Exception catch (error) {
      // Un fichier illisible n'empêche pas de chercher dans les autres.
      DebugLog.instance.info(
        'Catalogue',
        'Paroles non indexées pour la recherche : $error',
      );
    }
  }

  Future<void> _restore() async {
    if (_loaded) return;
    _loaded = true;
    final File file;
    try {
      file = await _cacheFileOf();
      if (!await file.exists()) return;
    } on Exception {
      return;
    }
    try {
      final text = await file.readAsString();
      final restored = await Isolate.run(() => _decode(text));
      for (final e in restored) {
        _entries[e.path] = LyricsTextEntry(
          mtime: e.mtime,
          lines: e.lines,
          folded: e.folded,
        );
      }
    } on Object catch (error) {
      // Un cache : illisible, on le reconstruit, rien n'est perdu.
      _entries.clear();
      DebugLog.instance.warning(
        'Catalogue',
        'Index des paroles illisible : il sera reconstruit',
        error: error,
      );
    }
  }

  static List<({String path, int mtime, List<String> lines, String folded})>
  _decode(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! Map || decoded['version'] != _schemaVersion) {
      return const [];
    }
    final entries = decoded['entries'];
    if (entries is! Map) return const [];
    final out =
        <({String path, int mtime, List<String> lines, String folded})>[];
    for (final MapEntry(:key, :value) in entries.entries) {
      if (key is! String || value is! Map) continue;
      final mtime = value['m'];
      final rawLines = value['l'];
      if (mtime is! int || rawLines is! List) continue;
      final lines = [
        for (final l in rawLines)
          if (l is String) l,
      ];
      out.add((
        path: key,
        mtime: mtime,
        lines: lines,
        folded: LyricsTextEntry.foldLines(lines),
      ));
    }
    return out;
  }

  Future<void> _persist() async {
    if (!_dirty) return;
    _dirty = false;
    final snapshot = {
      for (final MapEntry(:key, :value) in _entries.entries)
        key: {'m': value.mtime, 'l': value.lines},
    };
    try {
      final text = await Isolate.run(
        () => jsonEncode({'version': _schemaVersion, 'entries': snapshot}),
      );
      await AtomicFile.writeString(await _cacheFileOf(), text);
    } on Exception catch (error) {
      // Un index non enregistré coûte une relecture au prochain lancement.
      DebugLog.instance.once(
        'lyrics-text-index-write',
        LogLevel.info,
        'Catalogue',
        'Index des paroles non enregistré',
        error: error,
      );
    }
  }
}
