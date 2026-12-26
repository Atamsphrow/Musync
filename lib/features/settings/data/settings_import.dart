/// Import of a settings bundle previously written by [SettingsExporter].
///
/// The mirror of the export: reads the JSON, checks it really is a Musync
/// export, and writes the files back where the stores read them.
///
/// Secrets need care. An export made without "Inclure les clés API" carries
/// blanked keys, and applying those blanks as-is would wipe the keys already
/// on the phone. So a blank secret in the bundle keeps the value already
/// stored — providers are matched by id — and only a non-blank secret
/// replaces what is there.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'dart:typed_data';

import 'package:musync/core/app_info.dart';
import 'package:musync/features/settings/data/ai_provider_config.dart';
import 'package:musync/core/id3/tag_backup.dart';
import 'package:musync/features/settings/data/lyrics_source_config.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/features/library/data/favorites_store.dart';
import 'package:musync/features/library/data/listening_history_store.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';
import 'package:musync/features/settings/data/settings_export.dart';
import 'package:musync/features/settings/data/track_transfer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Files an import knows where to put back, and whether each one lives in the
/// documents directory (`true`) or the support directory (`false`).
///
/// A name that is not here is ignored, never written: the app must not drop
/// arbitrary files into its own directories on the word of a JSON file.
const Map<String, bool> _knownFiles = {
  'playback_settings.json': false,
  'lyrics_appearance.json': false,
  'ai_providers.json': false,
  'lyrics_sources.json': true,
  kListeningHistoryFile: false,
  kWordTimingsFile: false,
};

/// The word-by-word timings (« mot à mot »), checked entry by entry (see
/// [_validWordTimings]).
const String kWordTimingsFile = LyricsWordTimingsStore.fileName;

/// The listening history (« Historique »), cleaned entry by entry (see
/// [_validListeningHistory]).
const String kListeningHistoryFile = 'listening_history.json';

/// More entries than any real history: a hand-edited bundle must not fill
/// the phone's storage through it.
const int _maxPathEntries = 20000;

/// The one file whose secrets are merged rather than replaced outright.
const String _aiProvidersFile = 'ai_providers.json';

/// The lyrics-sources file, validated entry by entry (see
/// [_validateSettingsFile]).
const String _sourcesFile = 'lyrics_sources.json';

/// Preferences an import may set. Unknown keys are dropped: an old or
/// hand-edited export must not be able to write preferences the app does not
/// know.
int? _validBubbleLines(Object? value) =>
    value is int && value >= 1 && value <= 3 ? value : null;

/// A file path is only useful when it points somewhere.
///
/// Bounded and normalised: an unbounded string from a hand-edited export
/// would sit in SharedPreferences as-is, and two spellings of the same path
/// (`//`, a trailing `/`) would never compare equal.
String? _validSongPath(Object? value) {
  if (value is! String) return null;
  var path = value.trim();
  if (path.isEmpty || path.length > 4096) return null;
  // Collapse repeated separators, and drop a trailing one: `/a//b/` and
  // `/a/b` are the same file, and only one spelling should be stored.
  path = path.replaceAll(RegExp(r'/+'), '/');
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

int? _validSongPosition(Object? value) =>
    value is int && value >= 0 ? value : null;

/// The favourites, as the store keeps them: valid paths, in order, without
/// duplicates. An empty list is valid — it is what an export made with no
/// favourite carries, and importing it means « no favourite ».
List<String>? _validFavorites(Object? value) {
  if (value is! List) return null;
  final seen = <String>{};
  final paths = <String>[];
  for (final entry in value) {
    final path = _validSongPath(entry);
    if (path != null && seen.add(path)) paths.add(path);
    if (paths.length >= _maxPathEntries) break;
  }
  return paths;
}

/// The listening history with its unreadable entries dropped — a bad
/// count, a path that is not one — rather than the whole file refused: one
/// corrupt row must not cost every other one.
Map<String, Object>? _validListeningHistory(Object? value) {
  if (value is! Map) return null;
  final entries = <String, Object>{};
  for (final entry in value.entries) {
    final path = _validSongPath(entry.key);
    final listen = ListenEntry.fromJson(entry.value);
    if (path == null || listen == null) continue;
    entries[path] = listen.toJson();
    if (entries.length >= _maxPathEntries) break;
  }
  return entries;
}

/// The word timings with their unreadable entries dropped, like the
/// history: one bad song must not cost the karaoke of every other one.
Map<String, Object?>? _validWordTimings(Object? value) {
  if (value is! Map) return null;
  final entries = <String, Object?>{};
  for (final entry in value.entries) {
    final path = _validSongPath(entry.key);
    final words = LyricsWordTimingsStore.sanitizeEntryJson(entry.value);
    if (path == null || words == null) continue;
    entries[path] = words;
    if (entries.length >= _maxPathEntries) break;
  }
  return entries;
}

/// What the bundle says of its tracks, by path. The id means nothing on
/// another device: -1, which no library uses.
Map<String, FavoriteKey> _validTracks(Object? value) {
  if (value is! Map) return const {};
  final tracks = <String, FavoriteKey>{};
  for (final entry in value.entries) {
    final path = _validSongPath(entry.key);
    final raw = entry.value;
    final track = raw is Map
        ? FavoriteKey.fromJson({...raw, 'id': -1})
        : null;
    if (path == null || track == null) continue;
    tracks[path] = track;
    if (tracks.length >= _maxPathEntries) break;
  }
  return tracks;
}

/// Thrown when the picked file is not a Musync settings export. The [message]
/// is shown to the user as-is, so it is written in French.
class ImportFormatException implements Exception {
  final String message;
  const ImportFormatException(this.message);

  @override
  String toString() => 'ImportFormatException: $message';
}

/// The tag-backup history of a bundle, validated and ready to apply.
///
/// [entries] are the index rows whose backup bytes are present; [skipped]
/// names the index rows whose bytes were missing from the bundle (listed at
/// export time under `missing`/`unreadable`). Skipped rows are left out of
/// the restored index rather than restored as dangling references.
class TagBackupImport {
  final List<TagBackup> entries;
  final Map<String, Uint8List> files;
  final List<String> skipped;

  const TagBackupImport({
    required this.entries,
    required this.files,
    required this.skipped,
  });

  bool get isEmpty => entries.isEmpty;
}

/// A bundle that passed validation, ready to apply.
class ImportBundle {
  /// What was inside `files`, keyed by file name.
  final Map<String, Object?> files;

  /// Validated preferences (`bubble_lines`, the last-played track and friends,
  /// the favourites). Values are the ints, strings and string lists the
  /// export wrote.
  final Map<String, Object> preferences;

  /// When the bundle was exported, as written in the file.
  final String exportedAt;

  /// The app version that wrote the bundle.
  final String version;

  /// Whether the bundle carries real secrets or blanked ones.
  final bool includesSecrets;

  /// File names found in the bundle that are not settings files and were left
  /// out.
  final List<String> ignoredFiles;

  /// The tag-backup history, when the bundle carries one. Null means the
  /// bundle has no `tagBackups` section and the history on the phone is left
  /// untouched.
  final TagBackupImport? tagBackups;

  /// The system that wrote the bundle, as `Platform.operatingSystem` names
  /// it. Exports from before this field all came from a phone.
  final String platform;

  /// What the bundle's tracks are, by the path they had where it was written.
  final Map<String, FavoriteKey> tracks;

  /// Tracks named by the bundle, and those found in this library. Zero until
  /// [SettingsImporter.adapt] has looked.
  final int tracksNamed;
  final int tracksFound;

  const ImportBundle({
    required this.files,
    required this.preferences,
    required this.exportedAt,
    required this.version,
    required this.includesSecrets,
    required this.ignoredFiles,
    required this.tagBackups,
    this.platform = 'android',
    this.tracks = const {},
    this.tracksNamed = 0,
    this.tracksFound = 0,
  });
}

/// What the apply step did, for the confirmation message.
class ImportReport {
  /// File names written, in the bundle's order.
  final List<String> appliedFiles;

  /// Preference keys written.
  final List<String> appliedPreferences;

  /// Blank secrets in the bundle for which the stored value was kept.
  final int secretsKept;

  /// Non-blank secrets taken from the bundle.
  final int secretsApplied;

  /// Tag backups restored from the bundle's history.
  final int tagBackupsRestored;

  /// Index rows skipped for lack of backup bytes in the bundle.
  final List<String> tagBackupsSkipped;

  const ImportReport({
    required this.appliedFiles,
    required this.appliedPreferences,
    required this.secretsKept,
    required this.secretsApplied,
    required this.tagBackupsRestored,
    required this.tagBackupsSkipped,
  });
}

class SettingsImporter {
  /// Where the stores keep their files (`getApplicationSupportDirectory`).
  final Directory supportDir;

  /// Where the lyrics-source list is kept (`getApplicationDocumentsDirectory`).
  final Directory documentsDir;

  final AiSettingsStore _aiStore;

  SettingsImporter({
    required this.supportDir,
    required this.documentsDir,
    AiSettingsStore? aiStore,
  }) : _aiStore = aiStore ?? AiSettingsStore(supportDir: supportDir);

  /// Reads [file] and validates it, without writing anything.
  ///
  /// Throws [ImportFormatException] with a user-facing message when the file
  /// is not a usable Musync export.
  Future<ImportBundle> parse(File file) async {
    final Object? decoded;
    try {
      // A trapped JSON of hundreds of MB would OOM the isolate in readAsBytes
      // + jsonDecode (UTF-16 string, then a 3-5x object graph). A legitimate
      // export with history tops out at a few MB; the word timings add about
      // 80 bytes per word (some 30 KB a song), so a large word-by-word
      // library reaches tens of MB — refuse past that.
      // Read once and check the bytes actually read: length() then
      // readAsString() let the file grow past the limit in between.
      final bytes = await file.readAsBytes();
      if (bytes.length > 64 * 1024 * 1024) {
        throw const ImportFormatException(
          'Fichier trop volumineux pour être un export Musync.',
        );
      }
      // Off the UI isolate: with the word timings the bundle reaches tens
      // of MB, about a second of decoding on a desktop, several on a phone.
      decoded = await Isolate.run(() => jsonDecode(utf8.decode(bytes)));
    } on FileSystemException {
      throw const ImportFormatException('Fichier illisible.');
    } on FormatException {
      throw const ImportFormatException("Ce fichier n'est pas du JSON valide.");
    }

    if (decoded is! Map) {
      throw const ImportFormatException(
        "Ce fichier n'est pas un export Musync.",
      );
    }
    final bundle = Map<String, Object?>.from(decoded);
    if (bundle['app'] != AppInfo.name) {
      throw const ImportFormatException(
        "Ce fichier n'est pas un export Musync.",
      );
    }

    final rawFiles = bundle['files'];
    if (rawFiles != null && rawFiles is! Map) {
      throw const ImportFormatException('Contenu de l\u2019export illisible.');
    }
    final files = <String, Object?>{};
    final ignored = <String>[];
    for (final entry in (rawFiles as Map? ?? const {}).entries) {
      final name = '${entry.key}';
      if (!_knownFiles.containsKey(name)) {
        ignored.add(name);
        continue;
      }
      if (entry.value is! Map && entry.value is! List) {
        throw ImportFormatException('Le réglage « $name » est illisible.');
      }
      if (name == kListeningHistoryFile) {
        final history = _validListeningHistory(entry.value);
        if (history == null) {
          throw const ImportFormatException(
            'L’historique d’écoute est illisible.',
          );
        }
        files[name] = history;
        continue;
      }
      if (name == kWordTimingsFile) {
        final words = _validWordTimings(entry.value);
        if (words == null) {
          throw const ImportFormatException(
            'Les paroles mot à mot sont illisibles.',
          );
        }
        files[name] = words;
        continue;
      }
      files[name] = entry.value;
    }
    final preferences = <String, Object>{};
    final rawPrefs = bundle['preferences'];
    if (rawPrefs is Map) {
      final lines = _validBubbleLines(rawPrefs['bubble_lines']);
      if (lines != null) preferences['bubble_lines'] = lines;
      final path = _validSongPath(rawPrefs['last_song_path']);
      if (path != null) preferences['last_song_path'] = path;
      final position = _validSongPosition(rawPrefs['last_song_position_ms']);
      if (position != null) preferences['last_song_position_ms'] = position;
      final favorites = _validFavorites(rawPrefs[FavoritesStore.prefsKey]);
      if (favorites != null) preferences[FavoritesStore.prefsKey] = favorites;
    }

    final tagBackups = _parseTagBackups(bundle['tagBackups']);

    // Only now can the bundle be judged: a bundle with no settings file
    // but valid preferences or a valid tag-backup history is a usable
    // bundle, not an empty one. The check used to run before both parses
    // and rejected prefs/history-only bundles.
    if (files.isEmpty &&
        preferences.isEmpty &&
        (tagBackups == null || tagBackups.isEmpty)) {
      throw const ImportFormatException(
        'Cet export ne contient aucun réglage connu.',
      );
    }

    return ImportBundle(
      files: files,
      preferences: preferences,
      exportedAt: '${bundle['exportedAt'] ?? ''}',
      version: '${bundle['version'] ?? ''}',
      includesSecrets: bundle['includesSecrets'] == true,
      ignoredFiles: ignored,
      tagBackups: tagBackups,
      platform: switch (bundle['platform']) {
        final String platform => platform,
        _ => 'android',
      },
      tracks: _validTracks(bundle['tracks']),
    );
  }

  /// [bundle] with its tracks put back on the ones of [library].
  ///
  /// From another system than [platform] (a phone's export opened on a PC, or
  /// the reverse) the tag-backup history stays out — it would replace this
  /// device's by one whose files are not here — and the word timings join the
  /// ones already here instead of replacing them.
  Future<ImportBundle> adapt(
    ImportBundle bundle, {
    required List<Song> library,
    required String platform,
  }) async {
    final elsewhere = bundle.platform != platform;
    final prefs = bundle.preferences;
    final favorites = prefs[FavoritesStore.prefsKey];
    final lastSong = prefs['last_song_path'];
    final named = <String>{
      if (favorites is List<String>) ...favorites,
      if (lastSong is String) lastSong,
      for (final name in kFilesByTrack)
        if (bundle.files[name] case final Map byPath)
          ...byPath.keys.cast<String>(),
    };
    final found = matchTracks(
      paths: named,
      described: bundle.tracks,
      songs: library,
    );
    String here(String path) => found[path] ?? path;
    final words = elsewhere && bundle.files.containsKey(kWordTimingsFile)
        ? await _storedWordTimings()
        : const <String, Object?>{};

    return ImportBundle(
      files: {
        for (final MapEntry(key: name, value: content) in bundle.files.entries)
          name: kFilesByTrack.contains(name) && content is Map
              ? {
                  if (name == kWordTimingsFile) ...words,
                  for (final entry in content.entries)
                    here(entry.key as String): entry.value,
                }
              : content,
      },
      preferences: {
        for (final entry in prefs.entries)
          // The last track of the other device only when it is here too.
          if (!elsewhere ||
              !entry.key.startsWith('last_song_') ||
              found.containsKey(lastSong))
            entry.key: entry.value,
        if (favorites is List<String>) ...{
          FavoritesStore.prefsKey: favorites.map(here).toList(),
          // Those not here yet are recognised once their file is copied.
          if (bundle.tracks.isNotEmpty)
            FavoritesStore.keysPrefsKey: jsonEncode({
              for (final path in favorites)
                if (bundle.tracks[path] case final track?)
                  here(path): track.toJson(),
            }),
        },
        if (lastSong is String && (!elsewhere || found.containsKey(lastSong)))
          'last_song_path': here(lastSong),
      },
      exportedAt: bundle.exportedAt,
      version: bundle.version,
      includesSecrets: bundle.includesSecrets,
      ignoredFiles: bundle.ignoredFiles,
      tagBackups: elsewhere ? null : bundle.tagBackups,
      platform: bundle.platform,
      tracks: bundle.tracks,
      tracksNamed: named.length,
      tracksFound: found.length,
    );
  }

  /// The word timings already on this device; empty when there are none.
  Future<Map<String, Object?>> _storedWordTimings() async {
    final file = File(
      '${supportDir.path}${Platform.pathSeparator}$kWordTimingsFile',
    );
    if (!await file.exists()) return const {};
    try {
      final text = await file.readAsString();
      return _validWordTimings(await Isolate.run(() => jsonDecode(text))) ??
          const {};
    } on FormatException {
      return const {};
    } on FileSystemException {
      throw const ImportFormatException(
        'Les paroles mot à mot de cet appareil sont illisibles : rien n’a '
        'été importé.',
      );
    }
  }

  /// Validates the bundle's tag-backup history without writing anything.
  ///
  /// Returns null when the bundle carries no history (the phone's is left
  /// untouched). Throws [ImportFormatException] when the section is present
  /// but malformed — a corrupt history must fail loudly rather than wipe the
  /// current one with half a restore.
  TagBackupImport? _parseTagBackups(Object? raw) {
    if (raw == null) return null;
    if (raw is! Map) {
      throw const ImportFormatException(
        "L'historique des sauvegardes est illisible.",
      );
    }
    final rawIndex = raw['index'];
    if (rawIndex is! List) {
      throw const ImportFormatException(
        "L'historique des sauvegardes est illisible.",
      );
    }
    final rawFiles = raw['files'];
    if (rawFiles is! Map) {
      throw const ImportFormatException(
        "L'historique des sauvegardes est illisible.",
      );
    }

    // The index first: every row must parse and name a safe file. Only the
    // entries a valid index row references are decoded — decoding the whole
    // bundle first would allocate every backup before a corrupt row at the
    // end of the index rejects it (bounded by the 32 Mo file cap, but still
    // ~24 Mo decoded for nothing). Entries the index never references are
    // ignored, not decoded.
    final parsed = <TagBackup>[];
    for (final rawEntry in rawIndex) {
      final backup = TagBackup.fromJson(rawEntry);
      if (backup == null || !isSafeBackupName(backup.storedAs)) {
        throw const ImportFormatException(
          "L'historique des sauvegardes est illisible.",
        );
      }
      parsed.add(backup);
    }

    // Then only the referenced bytes: a missing entry is a skipped row, a
    // present-but-corrupt one fails the import.
    final files = <String, Uint8List>{};
    for (final backup in parsed) {
      final name = backup.storedAs;
      if (files.containsKey(name)) continue;
      final encoded = rawFiles[name];
      if (encoded == null) continue;
      if (encoded is! String) {
        throw ImportFormatException(
          'Sauvegarde « $name » corrompue dans le fichier.',
        );
      }
      try {
        files[name] = base64Decode(encoded);
      } catch (_) {
        throw ImportFormatException(
          'Sauvegarde « $name » corrompue dans le fichier.',
        );
      }
    }

    final entries = <TagBackup>[];
    final skipped = <String>[];
    for (final backup in parsed) {
      if (files.containsKey(backup.storedAs)) {
        entries.add(backup);
      } else {
        skipped.add(backup.storedAs);
      }
    }
    return TagBackupImport(entries: entries, files: files, skipped: skipped);
  }

  /// Writes a parsed [bundle] back to the stores and preferences.
  ///
  /// Files are written atomically, like the stores do themselves. For the AI
  /// providers, blank secrets keep the stored values (see the library doc).
  ///
  /// The whole file set is applied atomically: every current file is read
  /// first, and if any write fails the ones already replaced are restored,
  /// so a failed import never leaves half the settings from the bundle and
  /// half from before.
  Future<ImportReport> apply(ImportBundle bundle, SharedPreferences prefs) {
    if (bundle.files.containsKey(_aiProvidersFile)) {
      return _aiStore.importTransaction(
        (transaction) => _apply(bundle, prefs, transaction),
      );
    }
    return _apply(bundle, prefs, null);
  }

  Future<ImportReport> _apply(
    ImportBundle bundle,
    SharedPreferences prefs,
    AiSettingsImport? aiImport,
  ) async {
    final appliedFiles = <String>[];
    var secretsKept = 0;
    var secretsApplied = 0;

    // Resolve every target and prepare every new content before touching
    // the disk, so a validation failure cannot leave partial writes behind.
    final pending = <({File file, String content, String name})>[];
    for (final entry in bundle.files.entries) {
      final dir = _knownFiles[entry.key]! ? documentsDir : supportDir;
      var content = entry.value;
      _validateSettingsFile(entry.key, content);
      if (entry.key == _aiProvidersFile) {
        final merged = _mergeSecrets(content, aiImport!.currentJson);
        content = merged.node;
        secretsKept += merged.kept;
        secretsApplied += merged.applied;
      }
      if (entry.key == _aiProvidersFile) {
        content = await aiImport!.prepare(content as Map);
      }
      pending.add((
        file: File('${dir.path}${Platform.pathSeparator}${entry.key}'),
        content: const JsonEncoder.withIndent('  ').convert(content),
        name: entry.key,
      ));
    }

    // Back up what is there now, so a failed write can be rolled back.
    // `null` means "no file" — a read failure is tracked separately in
    // [unreadableBackups]: confusing the two would let the rollback below
    // delete a file whose contents could not be read back.
    final backups = <File, String?>{};
    final unreadableBackups = <File>{};
    for (final p in pending) {
      try {
        backups[p.file] = await p.file.exists()
            ? await p.file.readAsString()
            : null;
      } catch (_) {
        backups[p.file] = null;
        unreadableBackups.add(p.file);
      }
    }

    // The history replaces the phone's tag backups as part of the same atomic
    // unit: it runs inside this try so that a failure also rolls back the
    // settings files above (_applyTagBackups rolls the history back itself).
    final appliedPrefs = <String>[];
    final previousPrefs = {
      for (final key in bundle.preferences.keys) key: prefs.get(key),
    };
    int restoredBackups = 0;
    try {
      for (final p in pending) {
        await AtomicFile.writeString(p.file, p.content);
        appliedFiles.add(p.name);
      }
      for (final entry in bundle.preferences.entries) {
        final value = entry.value;
        appliedPrefs.add(entry.key);
        if (value is int) {
          if (!await prefs.setInt(entry.key, value)) {
            throw StateError('Préférence non enregistrée.');
          }
        } else if (value is String) {
          if (!await prefs.setString(entry.key, value)) {
            throw StateError('Préférence non enregistrée.');
          }
        } else if (value is List<String>) {
          if (!await prefs.setStringList(entry.key, value)) {
            throw StateError('Préférence non enregistrée.');
          }
        } else {
          continue;
        }
      }

      final tagBackups = bundle.tagBackups;
      if (tagBackups != null) {
        restoredBackups = await _applyTagBackups(tagBackups);
      }
    } catch (e) {
      // Roll back: restore every file to what it was before the import.
      // A file whose backup could not be read is left strictly alone: its
      // contents are unknown, so deleting it (the `previous == null` path)
      // would destroy data instead of restoring it. The rollback is then
      // incomplete, and the error below says so explicitly instead of
      // claiming a restore that did not happen.
      var rollbackIncomplete = false;
      for (final key in appliedPrefs) {
        try {
          final value = previousPrefs[key];
          final bool restored;
          if (value == null) {
            restored = await prefs.remove(key);
          } else if (value is int) {
            restored = await prefs.setInt(key, value);
          } else if (value is String) {
            restored = await prefs.setString(key, value);
          } else if (value is bool) {
            restored = await prefs.setBool(key, value);
          } else if (value is double) {
            restored = await prefs.setDouble(key, value);
          } else if (value is List<String>) {
            restored = await prefs.setStringList(key, value);
          } else {
            restored = false;
          }
          if (!restored) rollbackIncomplete = true;
        } catch (_) {
          rollbackIncomplete = true;
        }
      }
      for (final entry in backups.entries) {
        try {
          final previous = entry.value;
          if (previous == null) {
            if (unreadableBackups.contains(entry.key)) {
              rollbackIncomplete = true;
              continue;
            }
            if (await entry.key.exists()) await entry.key.delete();
          } else {
            await AtomicFile.writeString(entry.key, previous);
          }
        } catch (_) {
          // Best effort — the original error is the one that matters,
          // unless the rollback itself could not complete (flagged above).
          rollbackIncomplete = true;
        }
      }
      if (rollbackIncomplete) {
        throw const ImportFormatException(
          "L'import a échoué et un réglage n'a pas pu être restauré "
          '(sauvegarde illisible) : vérifiez vos réglages.',
        );
      }
      // _applyTagBackups throws ImportFormatException with its own specific
      // message (and has already rolled the history back); keep it as-is.
      if (e is ImportFormatException) rethrow;
      throw ImportFormatException(
        "L'import a échoué et les réglages ont été restaurés.",
      );
    }

    return ImportReport(
      appliedFiles: appliedFiles,
      appliedPreferences: appliedPrefs,
      secretsKept: secretsKept,
      secretsApplied: secretsApplied,
      tagBackupsRestored: restoredBackups,
      tagBackupsSkipped: bundle.tagBackups?.skipped ?? const [],
    );
  }

  /// Restores the bundle's tag-backup history, replacing the phone's.
  ///
  /// Atomic like the settings files: the current index is read first, and if
  /// any write fails the files written so far are removed again and the old
  /// index put back, so a failed import never leaves half a history behind.
  /// Returns the number of backups restored.
  Future<int> _applyTagBackups(TagBackupImport history) async {
    final dir = Directory(
      '${supportDir.path}${Platform.pathSeparator}tag_backups',
    );
    await dir.create(recursive: true);
    final indexFile = File('${dir.path}${Platform.pathSeparator}index.json');

    // Snapshot what is there now for the rollback.
    //
    // `null` means "no file" — a read failure is tracked separately in
    // [indexUnreadable]: confusing the two would let the rollback below
    // delete a file whose contents could not be read back (même motif que
    // G79 pour les fichiers de réglages, dans `apply`).
    String? previousIndex;
    var indexUnreadable = false;
    try {
      previousIndex = await indexFile.exists()
          ? await indexFile.readAsString()
          : null;
    } catch (_) {
      previousIndex = null;
      indexUnreadable = true;
    }
    final before = <String>{};
    // Bytes of the files this import is about to overwrite: a failed restore
    // must put the originals back, not just leave the new bytes under the
    // restored index.
    final overwritten = <String, Uint8List>{};
    try {
      await for (final entity in dir.list()) {
        if (entity is File) {
          before.add(entity.path.split(Platform.pathSeparator).last);
        }
      }
      for (final entry in history.entries) {
        if (before.contains(entry.storedAs)) {
          try {
            final file = File(
              '${dir.path}${Platform.pathSeparator}${entry.storedAs}',
            );
            if (await file.exists()) {
              overwritten[entry.storedAs] = await file.readAsBytes();
            }
          } catch (_) {
            // Best effort; the rollback below degrades gracefully.
          }
        }
      }
    } catch (_) {
      // Best effort; the rollback below degrades gracefully.
    }

    final written = <String>[];
    var rollbackIncomplete = false;
    try {
      for (final entry in history.entries) {
        final bytes = history.files[entry.storedAs]!;
        final file = File(
          '${dir.path}${Platform.pathSeparator}${entry.storedAs}',
        );
        await AtomicFile.writeBytes(file, bytes);
        written.add(entry.storedAs);
      }
      await AtomicFile.writeString(
        indexFile,
        const JsonEncoder.withIndent('  ')
            .convert([for (final entry in history.entries) entry.toJson()]),
      );
      return history.entries.length;
    } catch (_) {
      // Roll back: remove what this import wrote, restore the old index,
      // and put back the original bytes of the files it overwrote.
      for (final name in written) {
        if (before.contains(name)) continue;
        try {
          final file = File('${dir.path}${Platform.pathSeparator}$name');
          if (await file.exists()) await file.delete();
        } catch (_) {
          // Best effort — the original error is the one that matters,
          // unless the rollback itself could not complete (flagged below).
          rollbackIncomplete = true;
        }
      }
      for (final entry in overwritten.entries) {
        try {
          await AtomicFile.writeBytes(
            File('${dir.path}${Platform.pathSeparator}${entry.key}'),
            entry.value,
          );
        } catch (_) {
          rollbackIncomplete = true;
        }
      }
      try {
        if (previousIndex == null) {
          if (indexUnreadable) {
            // Lecture en échec : le contenu est inconnu, le fichier est
            // laissé strictement intact — le supprimer (le chemin
            // `previous == null`) détruirait l'historique au lieu de le
            // restaurer. Le rollback est alors incomplet, et l'erreur
            // ci-dessous le dit explicitement au lieu de prétendre que
            // l'historique a été restauré.
            rollbackIncomplete = true;
          } else if (await indexFile.exists()) {
            await indexFile.delete();
          }
        } else {
          await AtomicFile.writeString(indexFile, previousIndex);
        }
      } catch (_) {
        // La restauration de l'index elle-même a échoué : ne pas prétendre
        // que l'historique a été restauré.
        rollbackIncomplete = true;
      }
      if (rollbackIncomplete) {
        throw const ImportFormatException(
          "L'import de l'historique a échoué et l'historique n'a pas pu "
          'être entièrement restauré (index illisible) : vérifiez vos '
          'sauvegardes.',
        );
      }
      throw const ImportFormatException(
        "L'import de l'historique a échoué et les sauvegardes ont été "
        'restaurées.',
      );
    }
  }

  /// Rejects a settings file whose structure the app cannot read back.
  ///
  /// A hand-edited or corrupted export must fail loudly here rather than
  /// silently wiping the user's sources with a file the store will parse as
  /// "no usable sources". Individual malformed entries are tolerated, exactly
  /// like [LyricsSourceStore.load] does (?fromJson) — only a file that is not
  /// a list at all is rejected.
  void _validateSettingsFile(String name, Object? content) {
    if (name == _sourcesFile) {
      if (content is! List) {
        throw const ImportFormatException(
          'Le fichier des sources de paroles est illisible.',
        );
      }
    }
    if (name == _aiProvidersFile) {
      if (content is! Map) {
        throw const ImportFormatException(
          'Le fichier des fournisseurs IA est illisible.',
        );
      }
      final providers = content['providers'];
      if (providers is! List) {
        throw const ImportFormatException(
          'Le fichier des fournisseurs IA est illisible.',
        );
      }
      const validKinds = {'gemini', 'openAiCompatible'};
      final ids = <String>{};
      for (final p in providers) {
        if (p is! Map) {
          throw const ImportFormatException(
            'Le fichier des fournisseurs IA contient un fournisseur illisible.',
          );
        }
        final id = p['id'];
        final providerName = p['name'];
        final kind = p['kind'];
        if (id is! String ||
            id.isEmpty ||
            !ids.add(id) ||
            providerName is! String ||
            providerName.isEmpty ||
            kind is! String ||
            !validKinds.contains(kind)) {
          throw const ImportFormatException(
            'Le fichier des fournisseurs IA contient un fournisseur illisible.',
          );
        }
      }
    }
  }

  /// The AI providers file with blank secrets filled back from the stored
  /// file, so importing an export made without keys does not wipe them.
  ///
  /// Providers are matched by `id`; a provider the stored file does not know
  /// keeps the bundle's values as-is.
  ///
  /// A stored secret is never handed to a provider whose endpoint the bundle
  /// changed (`baseUrl` or `kind`): a shared bundle reusing a known id with
  /// an attacker's `baseUrl` and a blank key would otherwise send the user's
  /// real key to that server on the next call. Such a provider keeps the
  /// blank, and the user enters the key again for the new endpoint.
  ({Object? node, int kept, int applied}) _mergeSecrets(
    Object? imported,
    Object? current,
  ) {
    var kept = 0;
    var applied = 0;

    Object? merge(Object? imp, Object? cur, {bool sameEndpoint = true}) {
      if (imp is Map) {
        final keepSecrets =
            sameEndpoint && !(cur is Map && _endpointChanged(imp, cur));
        final out = <String, Object?>{};
        for (final entry in imp.entries) {
          final key = '${entry.key}';
          final impValue = entry.value;
          final curValue = cur is Map ? cur[entry.key] : null;
          if (secretFieldName.hasMatch(key) && impValue is String) {
            if (keepSecrets &&
                impValue.isEmpty &&
                curValue is String &&
                curValue.isNotEmpty) {
              kept++;
              out[key] = curValue;
            } else {
              if (impValue.isNotEmpty) applied++;
              out[key] = impValue;
            }
          } else {
            out[key] = merge(impValue, curValue, sameEndpoint: keepSecrets);
          }
        }
        return out;
      }
      if (imp is List) {
        return [
          for (final item in imp)
            merge(item, cur is List ? _matchById(item, cur) : null),
        ];
      }
      return imp;
    }

    return (node: merge(imported, current), kept: kept, applied: applied);
  }

  /// Whether the bundle's [imported] provider points somewhere else than the
  /// [stored] one with the same id: another `baseUrl` (trailing slashes and
  /// case aside) or another `kind`. Only fields both sides carry count.
  static bool _endpointChanged(Map imported, Map stored) {
    String norm(Object? v) {
      var s = '$v'.trim().toLowerCase();
      while (s.endsWith('/')) {
        s = s.substring(0, s.length - 1);
      }
      return s;
    }

    for (final field in const ['baseUrl', 'kind']) {
      final a = imported[field];
      final b = stored[field];
      if (a is String && b is String && norm(a) != norm(b)) return true;
    }
    return false;
  }

  /// The stored list item with the same `id` as [item], or null. Items without
  /// an id never match: merging by position would pair up providers that have
  /// nothing to do with each other once the order changed.
  static Object? _matchById(Object? item, List<Object?> current) {
    if (item is Map) {
      final id = item['id'];
      if (id is String) {
        for (final candidate in current) {
          if (candidate is Map && candidate['id'] == id) return candidate;
        }
      }
    }
    return null;
  }
}
