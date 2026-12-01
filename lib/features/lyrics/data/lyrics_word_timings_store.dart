/// Word timings that survive a restart.
///
/// A `SyncedLyrics` with words only exists in memory: the file formats the
/// app writes (SYLT/USLT/LRC) are line-level, so the words die at the
/// write. This store keeps them app-side, keyed by the file path and the
/// hash of the lyrics *text* — never in an enriched `.lrc` sidecar, which
/// other players would show raw.
///
/// One JSON file in the support dir (`lyrics_word_timings.json`), entries
/// cached in memory, atomic writes — the `LyricsMismatchStore` pattern.
///
/// Words are stored as offsets from their line's timestamp, not as absolute
/// track times: a nudge moves the line, and the words move with it for
/// free — no store update on any nudge or editor save. The key excludes
/// timestamps for the same reason: a retimed lyric keeps its words, while
/// editing one line's text changes the hash and the words stop attaching
/// (safe fallback: the line just renders without karaoke).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/utils/unreadable_file.dart';
import 'package:path_provider/path_provider.dart';

/// One stored entry: the words of one file's lyrics.
///
/// [lines] maps a line index (into the synced lines, in order) to that
/// line's words, each word's `start` being its offset from the line's
/// timestamp — see the file doc.
typedef _WordEntry = ({String hash, Map<int, List<LyricWord>> lines});

/// FNV-1a 64-bit over the synced line texts, in order, as a hex string.
///
/// Text only — timestamps deliberately excluded, so retiming a lyric does
/// not invalidate its words. Separate from `lyricsContentHash` (which mixes
/// timestamps in, for change detection): the two answer different
/// questions, and sharing one would silently break the other.
String lyricsWordsHash(SyncedLyrics synced) {
  var h = 0xcbf29ce484222325;
  void mix(int value) {
    h = (h ^ value) * 0x100000001b3;
  }

  for (final line in synced.lines) {
    for (final unit in line.text.codeUnits) {
      mix(unit);
    }
    mix(0xFF); // Separator: "ab"+"c" must differ from "a"+"bc".
  }
  return h.toUnsigned(64).toRadixString(16);
}

/// Lit et parse le fichier du store. Top-level et synchrone : il tourne
/// dans un isolate de fond (voir `LyricsWordTimingsStore._load`), jamais
/// sur l'isolate principal — le fichier contient les mots de TOUS les
/// morceaux, et sa lecture + son `jsonDecode` + la construction des
/// entrées coûtent en proportion de sa taille.
///
/// Illisible = aucune parole mot à mot : le comportement d'avant, les
/// lignes s'affichent sans karaoké.
///
/// Rend aussi `unreadable` : le fichier existe mais n'est pas un store —
/// l'appelant le met de côté (sur l'isolate principal, où vit le journal)
/// avant que la prochaine sauvegarde ne l'écrase.
///
/// `readFailed` : le fichier n'a pas pu être lu (E/S), à ne pas renommer.
({Map<String, _WordEntry> entries, bool unreadable, bool readFailed})
_chargerEntrees(String path) {
  final loaded = <String, _WordEntry>{};
  final file = File(path);
  final String raw;
  try {
    if (!file.existsSync()) {
      return (entries: loaded, unreadable: false, readFailed: false);
    }
    raw = file.readAsStringSync();
  } on FileSystemException {
    return (entries: loaded, unreadable: true, readFailed: true);
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      return (entries: loaded, unreadable: true, readFailed: false);
    }
    for (final entry in decoded.entries) {
      final parsed = _entryFromJson(entry.value);
      if (parsed != null) loaded['${entry.key}'] = parsed;
    }
    return (entries: loaded, unreadable: false, readFailed: false);
  } catch (_) {
    return (
      entries: <String, _WordEntry>{},
      unreadable: true,
      readFailed: false,
    );
  }
}

_WordEntry? _entryFromJson(Object? raw) {
  if (raw is! Map) return null;
  final hash = raw['hash'];
  final rawLines = raw['lines'];
  if (hash is! String || rawLines is! Map) return null;
  final lines = <int, List<LyricWord>>{};
  for (final lineEntry in rawLines.entries) {
    final index = int.tryParse('${lineEntry.key}');
    final rawWords = lineEntry.value;
    if (index == null || rawWords is! List) continue;
    final words = <LyricWord>[];
    for (final rawWord in rawWords) {
      if (rawWord is! Map) continue;
      final offsetMs = rawWord['offsetMs'];
      final durationMs = rawWord['durationMs'];
      final text = rawWord['text'];
      if (offsetMs is! int || durationMs is! int || text is! String) {
        continue;
      }
      words.add(
        LyricWord(
          start: Duration(milliseconds: offsetMs),
          duration: Duration(milliseconds: durationMs),
          text: text,
          isBackground: rawWord['isBackground'] == true,
        ),
      );
    }
    if (words.isNotEmpty) lines[index] = words;
  }
  if (lines.isEmpty) return null;
  return (hash: hash, lines: lines);
}

class LyricsWordTimingsStore {
  /// Overridable so tests do not need `path_provider`.
  final Directory? root;

  LyricsWordTimingsStore({this.root});

  static const String _fileName = fileName;

  /// The store's file, in the support directory — named for the settings
  /// export, which carries it.
  static const String fileName = 'lyrics_word_timings.json';

  Map<String, _WordEntry>? _entries; // path -> entry

  /// Chargement en cours : deux lecteurs qui arrivent ensemble au premier
  /// accès partagent la même lecture au lieu d'en lancer deux.
  Future<Map<String, _WordEntry>>? _loading;
  bool _dirty = false;

  Future<File> _file() async {
    final dir = root ?? await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  Future<Map<String, _WordEntry>> _load() {
    final cached = _entries;
    if (cached != null) return Future.value(cached);
    return _loading ??= _loadFromDisk();
  }

  Future<Map<String, _WordEntry>> _loadFromDisk() async {
    final generation = _generation;
    final sw = Stopwatch()..start();
    Map<String, _WordEntry> loaded;
    try {
      final file = await _file();
      ({Map<String, _WordEntry> entries, bool unreadable, bool readFailed})
      result;
      try {
        result = await compute(_chargerEntrees, file.path);
      } catch (_) {
        // Pas d'isolate de fond disponible : même travail, sur place.
        result = _chargerEntrees(file.path);
      }
      loaded = result.entries;
      if (result.unreadable) {
        await setAsideUnreadable(
          file,
          'Paroles',
          result.readFailed
              ? FileSystemException('Lecture impossible', file.path)
              : null,
        );
      }
    } catch (_) {
      loaded = <String, _WordEntry>{};
    }
    DebugLog.instance.info(
      'Perf',
      'store mots : chargé en ${sw.elapsedMilliseconds}ms '
      '(${loaded.length} morceau(x), lecture + parse hors UI)',
    );
    if (generation != _generation) return _load(); // Reloaded meanwhile.
    _loading = null;
    return _entries = loaded;
  }

  /// Stores the words of [synced] for [filePath], as offsets from their
  /// line's timestamp. Replaces any entry the path already had.
  ///
  /// A no-op when [synced] carries no words: nothing to store, and — above
  /// all — nothing to delete. The sync editor and the nudge sheet save
  /// lyrics without words, and their saves must never kill karaoke.
  /// Persisted by [save].
  Future<void> saveWords(String filePath, SyncedLyrics synced) async {
    final entries = await _load();
    final previous = entries[filePath];
    // Lines saved without their words (an editor save after one line was
    // retyped) keep the stored words that still fit them: a save only
    // replaces what it carries, it never wipes the other lines.
    final kept = previous == null
        ? const <int, List<LyricWord>>{}
        : _matchByContent(synced, previous.lines);
    final lines = <int, List<LyricWord>>{};
    for (var i = 0; i < synced.lines.length; i++) {
      final line = synced.lines[i];
      if (line.timestamp == null) continue;
      if (line.words.isEmpty) {
        final stored = kept[i];
        if (stored != null) lines[i] = stored;
        continue;
      }
      lines[i] = [
        for (final word in line.words)
          LyricWord(
            start: word.start - line.timestamp!,
            duration: word.duration,
            text: word.text,
            isBackground: word.isBackground,
          ),
      ];
    }
    if (lines.isEmpty) return;
    final isNew = !entries.containsKey(filePath);
    entries[filePath] = (hash: lyricsWordsHash(synced), lines: lines);
    _dirty = true;
    if (isNew) revision.value++;
  }

  /// The [synced] lyrics with their stored words attached, when an entry
  /// matches [filePath] and the lyrics text.
  ///
  /// Returns [synced] itself — same instance — when nothing matches: no
  /// entry, a text edited since (hash mismatch), or a corrupt store. A
  /// miss is a fallback to line-only lyrics, never an error.
  Future<SyncedLyrics> attachWords(
    String filePath,
    SyncedLyrics synced,
  ) async {
    try {
      final entry = (await _load())[filePath];
      if (entry == null) return synced;
      // Same text everywhere: by index, as stored. Otherwise each line
      // finds its own words by content, so editing one line (here or in
      // another app), inserting one, or deleting one costs only that
      // line's karaoke — not the whole song's.
      final byLine = entry.hash == lyricsWordsHash(synced)
          ? entry.lines
          : _matchByContent(synced, entry.lines);
      var changed = false;
      final lines = <LyricLine>[];
      for (var i = 0; i < synced.lines.length; i++) {
        final line = synced.lines[i];
        final stored = byLine[i];
        if (stored == null || stored.isEmpty || line.timestamp == null) {
          lines.add(line);
          continue;
        }
        changed = true;
        lines.add(
          line.copyWith(
            words: [
              for (final word in stored)
                LyricWord(
                  start: line.timestamp! + word.start,
                  duration: word.duration,
                  text: word.text,
                  isBackground: word.isBackground,
                ),
            ],
          ),
        );
      }
      return changed ? SyncedLyrics(lines) : synced;
    } catch (_) {
      return synced;
    }
  }

  /// Bumped whenever the set of songs with words may have changed (a save,
  /// a move, a reload), so the library's « Mot à mot » filter follows.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// The paths of every song that has word timings.
  Future<Set<String>> pathsWithWords() async =>
      (await _load()).keys.toSet();

  /// Forgets what is in memory, so the next read comes from disk: after a
  /// settings import wrote the file, the old cache must neither be shown nor
  /// saved back over the imported words.
  void reload() {
    _generation++;
    revision.value++;
    _entries = null;
    _loading = null;
    _dirty = false;
  }

  /// Bumped by [reload]: a load already in flight when the import wrote the
  /// file must not put the old words back when it lands.
  int _generation = 0;

  /// The words of a file that moved: the app renamed or moved [oldPath] to
  /// [newPath]. The moved entry wins over anything [newPath] already had.
  Future<void> movePath(String oldPath, String newPath) async {
    if (oldPath == newPath) return;
    final entries = await _load();
    final moved = entries.remove(oldPath);
    if (moved == null) return;
    entries[newPath] = moved;
    _dirty = true;
    revision.value++;
    await save();
  }

  /// One entry of an imported file, checked and rebuilt — or null when it
  /// is not one. Bounded, so a hand-edited bundle cannot fill the storage:
  /// at most [maxLines] lines, [maxWordsPerLine] words per line, and word
  /// texts of [maxWordLength] characters.
  static Map<String, Object?>? sanitizeEntryJson(
    Object? raw, {
    int maxLines = 2000,
    int maxWordsPerLine = 300,
    int maxWordLength = 200,
  }) {
    final entry = _entryFromJson(raw);
    if (entry == null) return null;
    final lines = <int, List<LyricWord>>{};
    for (final line in entry.lines.entries) {
      if (lines.length >= maxLines) break;
      final words = [
        for (final word in line.value.take(maxWordsPerLine))
          if (word.text.length <= maxWordLength &&
              !word.start.isNegative &&
              !word.duration.isNegative)
            word,
      ];
      if (words.isNotEmpty) lines[line.key] = words;
    }
    if (lines.isEmpty) return null;
    return _entryToJson((hash: entry.hash, lines: lines));
  }

  /// Écrit le store (atomiquement) s'il a changé.
  Future<void> save() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      final entries = await _load();
      await AtomicFile.writeString(
        await _file(),
        jsonEncode({
          for (final e in entries.entries) e.key: _entryToJson(e.value),
        }),
      );
    } catch (_) {
      // Best effort : la prochaine écriture réessaiera.
      _dirty = true;
    }
  }
}

Map<String, Object?> _entryToJson(_WordEntry entry) => {
  'hash': entry.hash,
  'lines': {
    for (final line in entry.lines.entries)
      '${line.key}': [
        for (final word in line.value)
          {
            'offsetMs': word.start.inMilliseconds,
            'durationMs': word.duration.inMilliseconds,
            'text': word.text,
            'isBackground': word.isBackground,
          },
      ],
  },
};

/// Le store partagé, injecté dans le dépôt et le lecteur.
///
/// Une seule instance pour toute l'app : le store met ses entrées en
/// cache en mémoire, donc une sauvegarde depuis l'écran de recherche
/// doit être visible du lecteur sans redémarrage.
final lyricsWordTimingsStoreProvider = Provider<LyricsWordTimingsStore>(
  (ref) => LyricsWordTimingsStore(),
);

/// [text] without any whitespace: the key a line and its words share. Words
/// fit a line when their texts, glued, are the line's text without its
/// spaces — so a spacing fix (« Per co cet » → « Percocet ») keeps them,
/// and any real change of wording does not.
String _contentKey(String text) => text.replaceAll(RegExp(r'\s+'), '');

/// The keys [words] can match a line by: all of them glued, and the lead
/// vocal alone — a source may leave the backing vocals out of the line text.
Set<String> wordsContentKeys(List<LyricWord> words) => {
  _contentKey(words.map((w) => w.text).join()),
  _contentKey(words.where((w) => !w.isBackground).map((w) => w.text).join()),
}..remove('');

/// Whether [words] still spell [text] (see [wordsContentKeys]).
bool wordsFitText(List<LyricWord> words, String text) =>
    words.isNotEmpty && wordsContentKeys(words).contains(_contentKey(text));

/// The stored word lists of [stored] (by old line index) placed on the lines
/// of [synced] whose text they still fit, by new line index.
///
/// In order, each stored list used once: a chorus sung twice gets its words
/// twice, in the order they were stored, and a line whose text changed gets
/// none — it falls back to line-by-line, never to someone else's words.
Map<int, List<LyricWord>> _matchByContent(
  SyncedLyrics synced,
  Map<int, List<LyricWord>> stored,
) {
  final available = <String, List<List<LyricWord>>>{};
  final indexes = stored.keys.toList()..sort();
  for (final index in indexes) {
    final words = stored[index]!;
    if (words.isEmpty) continue;
    for (final key in wordsContentKeys(words)) {
      (available[key] ??= []).add(words);
    }
  }
  final used = <List<LyricWord>>{};
  final matched = <int, List<LyricWord>>{};
  for (var i = 0; i < synced.lines.length; i++) {
    final line = synced.lines[i];
    if (line.timestamp == null) continue;
    final candidates = available[_contentKey(line.text)];
    if (candidates == null) continue;
    final pick = candidates.where((w) => !used.contains(w)).firstOrNull;
    if (pick == null) continue;
    used.add(pick);
    matched[i] = pick;
  }
  return matched;
}
