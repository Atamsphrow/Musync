/// Export of the app's settings and configuration to a single JSON file.
///
/// The bundle holds the settings stores as they are on disk (playback, lyrics
/// sources, AI providers, the listening history), the few values kept in
/// SharedPreferences (the favourites among them), and the
/// tag-backup history (`tag_backups/`): the index plus every referenced backup,
/// base64-encoded. The backups only make sense on the phone whose files they
/// belong to — restoring them elsewhere would point at tracks that are not
/// there — but they are exactly what a reinstall wipes, so they travel along.
/// The bundle also says which system wrote it and what each track it names is
/// (`tracks`), so that another device can find them (see track_transfer.dart).
/// The bundle does not hold the debug journal or caches that rebuild
/// themselves.
///
/// Secrets — API keys and tokens — are blanked unless the caller asks for them:
/// the file lands in a folder every app can read, and is the kind of thing that
/// gets sent to someone to explain a problem.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:musync/core/app_info.dart';
import 'package:musync/core/id3/tag_backup.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/features/library/data/favorites_store.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/settings/data/ai_provider_config.dart';

/// Value a blanked secret is replaced with. The key stays, so the export still
/// shows that a provider was configured.
const String kExportRedacted = '';

/// A `storedAs` that may name a file inside `tag_backups/`.
///
/// Plain file name only — no separators, no parent references. Both sides of
/// the history transfer enforce this: the bundle must never be a vehicle for
/// writing outside the backup directory.
bool isSafeBackupName(String name) =>
    name.isNotEmpty &&
    name.length <= 128 &&
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(name) &&
    !name.contains('..');

/// Field names taken for secrets, wherever they appear in the JSON.
///
/// Public so the import can apply the same definition: a secret blanked in an
/// export must be recognised as a secret again when the file comes back.
final RegExp secretFieldName = RegExp(
  r'api.?key|token|secret|authorization|password',
  caseSensitive: false,
);

/// Files of the bundle, and which directory each one lives in.
class _Source {
  final String fileName;
  final bool inDocuments;
  const _Source(this.fileName, {this.inDocuments = false});
}

const List<_Source> _sources = [
  _Source('playback_settings.json'),
  _Source('lyrics_appearance.json'),
  _Source('ai_providers.json'),
  _Source('lyrics_sources.json', inDocuments: true),
  // The « Historique » view: what a reinstall wipes, like the favourites
  // carried in the preferences.
  _Source('listening_history.json'),
  // The word-by-word timings: they live only app-side (the audio formats
  // are line-level), so a reinstall or « effacer les données » loses every
  // karaoke unless they are carried here.
  _Source('lyrics_word_timings.json'),
];

/// The files of the bundle that are one entry per track, by path.
const List<String> kFilesByTrack = [
  'listening_history.json',
  'lyrics_word_timings.json',
];

class SettingsExporter {
  /// Where the stores keep their files (`getApplicationSupportDirectory`).
  final Directory supportDir;

  /// Where the lyrics-source list is kept (`getApplicationDocumentsDirectory`).
  final Directory documentsDir;

  const SettingsExporter({
    required this.supportDir,
    required this.documentsDir,
  });

  /// The bundle as a JSON-encodable map.
  ///
  /// [preferences] are the SharedPreferences values worth carrying, already
  /// picked by the caller. Files that are missing are left out; files that exist
  /// but cannot be read are listed under `unreadable` rather than failing the
  /// whole export. [library] describes the tracks the bundle names.
  Future<Map<String, Object?>> build({
    bool includeSecrets = false,
    AiSettings? aiSettings,
    Map<String, Object?> preferences = const {},
    List<Song> library = const [],
    DateTime? now,
  }) async {
    final files = <String, Object?>{};
    final unreadable = <String>[];

    for (final source in _sources) {
      final dir = source.inDocuments ? documentsDir : supportDir;
      final file = File(
        '${dir.path}${Platform.pathSeparator}${source.fileName}',
      );
      if (!await file.exists()) continue;
      try {
        final text = await file.readAsString();
        // Off the UI isolate: the word timings alone can be tens of MB.
        final decoded = await Isolate.run(() => jsonDecode(text));
        // The on-disk file is intentionally secret-free. A user explicitly
        // requesting a portable export can opt in to adding vault-held keys.
        if (includeSecrets &&
            source.fileName == 'ai_providers.json' &&
            aiSettings != null &&
            decoded is Map) {
          final keysById = {
            for (final provider in aiSettings.providers)
              provider.id: provider.apiKey,
          };
          final rows = decoded['providers'];
          files[source.fileName] = {
            ...decoded,
            if (rows is List)
              'providers': [
                for (final row in rows)
                  if (row is Map)
                    {...row, 'apiKey': keysById[row['id']] ?? ''}
                  else
                    row,
              ],
          };
        } else {
          files[source.fileName] = includeSecrets ? decoded : redact(decoded);
        }
      } on FormatException {
        unreadable.add(source.fileName);
      } on FileSystemException {
        unreadable.add(source.fileName);
      }
    }

    return {
      'app': AppInfo.name,
      'version': AppInfo.version,
      'platform': Platform.operatingSystem,
      'exportedAt': (now ?? DateTime.now()).toIso8601String(),
      'includesSecrets': includeSecrets,
      'files': files,
      'preferences': preferences,
      'tracks': _describeTracks(files, preferences, library),
      'tagBackups': await _exportTagBackups(),
      if (unreadable.isNotEmpty) 'unreadable': unreadable,
    };
  }

  /// What each track named by [files] and [preferences] is, by path.
  static Map<String, Object?> _describeTracks(
    Map<String, Object?> files,
    Map<String, Object?> preferences,
    List<Song> library,
  ) {
    final favorites = preferences[FavoritesStore.prefsKey];
    final named = {
      if (favorites is List) ...favorites,
      preferences['last_song_path'],
      for (final name in kFilesByTrack)
        if (files[name] case final Map byPath) ...byPath.keys,
    };
    return {
      for (final song in library)
        if (named.contains(song.filePath))
          song.filePath: {
            'title': song.title,
            'artist': song.artist,
            'duration': song.duration,
          },
    };
  }

  /// The whole tag-backup history: the index plus every backup it references,
  /// base64-encoded so the bundle stays one JSON file.
  ///
  /// Backups the index references but whose file is gone (or unreadable) do
  /// not fail the export: they are listed under `missing` / `unreadable` and
  /// the rest travels. A `storedAs` that is not a plain file name is never
  /// read — the bundle must not be a vehicle for path traversal, even from
  /// this phone's own index.
  Future<Map<String, Object?>> _exportTagBackups() async {
    final dir = Directory(
      '${supportDir.path}${Platform.pathSeparator}tag_backups',
    );
    final index = <Map<String, Object?>>[];
    final files = <String, String>{};
    final missing = <String>[];
    final unreadable = <String>[];

    final indexFile = File('${dir.path}${Platform.pathSeparator}index.json');
    if (!await indexFile.exists()) {
      return {'index': index, 'files': files};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(await indexFile.readAsString());
    } catch (_) {
      return {
        'index': index,
        'files': files,
        'unreadable': ['index.json'],
      };
    }
    if (decoded is! List) {
      return {
        'index': index,
        'files': files,
        'unreadable': ['index.json'],
      };
    }

    for (final raw in decoded) {
      final entry = TagBackup.fromJson(raw);
      if (entry == null) continue;
      index.add(entry.toJson());
      final storedAs = entry.storedAs;
      if (!isSafeBackupName(storedAs)) continue;
      final file = File('${dir.path}${Platform.pathSeparator}$storedAs');
      // A symlink inside the backup directory would be followed by
      // readAsBytes: refuse it rather than exporting whatever it points at.
      // The name check above stops path traversal; this stops the link.
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.link) {
        unreadable.add(storedAs);
        continue;
      }
      if (!await file.exists()) {
        missing.add(storedAs);
        continue;
      }
      try {
        files[storedAs] = base64Encode(await file.readAsBytes());
      } catch (_) {
        unreadable.add(storedAs);
      }
    }

    return {
      'index': index,
      'files': files,
      if (missing.isNotEmpty) 'missing': missing,
      if (unreadable.isNotEmpty) 'unreadable': unreadable,
    };
  }

  /// Writes the bundle into [targetDir] and returns the file.
  ///
  /// The name carries the time, so an export never replaces an earlier one.
  Future<File> exportTo(
    Directory targetDir, {
    bool includeSecrets = false,
    AiSettings? aiSettings,
    Map<String, Object?> preferences = const {},
    DateTime? now,
  }) async {
    final moment = now ?? DateTime.now();
    final bundle = await build(
      includeSecrets: includeSecrets,
      preferences: preferences,
      now: moment,
      aiSettings: aiSettings,
    );

    await targetDir.create(recursive: true);
    final file = File(
      '${targetDir.path}${Platform.pathSeparator}'
      'musync-export-${_stamp(moment)}.json',
    );
    // The bundle carries caller-provided preferences as-is: an unencodable
    // value must fail here with a message that says so, not as a bare
    // JsonUnsupportedObjectError from inside the encoder.
    final String encoded;
    try {
      encoded = const JsonEncoder.withIndent('  ').convert(bundle);
    } on JsonUnsupportedObjectError catch (error) {
      throw StateError(
        'Export impossible : une valeur des réglages ne peut pas être '
        'encodée en JSON (${error.unsupportedObject}).',
      );
    }
    await AtomicFile.writeString(file, encoded);
    return file;
  }

  /// A copy of [node] with every secret blanked, however deep it sits.
  static Object? redact(Object? node) {
    if (node is Map) {
      return {
        for (final entry in node.entries)
          '${entry.key}':
              secretFieldName.hasMatch('${entry.key}') && entry.value is String
              ? kExportRedacted
              : redact(entry.value),
      };
    }
    if (node is List) return [for (final item in node) redact(item)];
    return node;
  }

  static String _stamp(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }
}
