/// La bibliothèque sur PC : l'équivalent de MediaStore, fait des dossiers
/// que l'utilisateur a choisis.
///
/// Mise à la place du plugin `on_audio_query`, elle répond aux deux seules
/// questions que Musync lui pose — la liste des morceaux et la pochette d'un
/// morceau. Le reste de l'app ne voit pas la différence.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:musync/core/audio/mp3_gapless.dart';
import 'package:musync/core/audio/vorbis_tags.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/m4a_writer.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/features/library/data/desktop/music_folders_store.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:on_audio_query_platform_interface/on_audio_query_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// What a scan keeps of a file, and the size and date that say whether it
/// still holds.
class _Entry {
  const _Entry({
    required this.size,
    required this.modifiedMs,
    required this.durationMs,
    this.title,
    this.artist,
    this.album,
  });

  final int size;
  final int modifiedMs;

  /// Null when the length cannot be read without decoding.
  final int? durationMs;
  final String? title;
  final String? artist;
  final String? album;

  List<Object?> toJson() =>
      [size, modifiedMs, durationMs, title, artist, album];

  static _Entry? fromJson(Object? json) => switch (json) {
    [
      final int size,
      final int modified,
      final int? duration,
      final String? title,
      final String? artist,
      final String? album,
    ] =>
      _Entry(
        size: size,
        modifiedMs: modified,
        durationMs: duration,
        title: title,
        artist: artist,
        album: album,
      ),
    _ => null,
  };
}

class DesktopAudioQuery extends OnAudioQueryPlatform {
  DesktopAudioQuery({
    this.folders = const MusicFoldersStore(),
    this.cacheRoot,
  });

  final MusicFoldersStore folders;

  /// Where the last scan is remembered; the app's data folder when null.
  final Directory? cacheRoot;

  static const Set<String> extensions = {
    '.mp3', '.m4a', '.flac', '.ogg', '.oga', '.opus', '.wav', '.aac', '.wma',
  };

  /// Files read at once: tag reads wait on the disk, but thousands of open
  /// files would be no faster.
  static const int _batch = 16;

  static const int _cacheVersion = 1;

  /// Covers up to this size are shown as they are, even as thumbnails.
  static const int _smallPicture = 40 * 1024;

  Map<String, _Entry>? _cache;
  Map<int, String> _pathById = const {};

  /// Files opened from outside the library, for their covers.
  final Map<int, String> _openedById = {};
  Future<List<SongModel>>? _scan;

  /// The songs found, one scan shared by whoever asks while it runs.
  @override
  Future<List<SongModel>> querySongs({
    SongSortType? sortType,
    OrderType? orderType,
    UriType? uriType,
    bool? ignoreCase,
    String? path,
  }) {
    final scan = _scanFolders();
    _scan = scan;
    return scan;
  }

  Future<List<SongModel>> _scanFolders() async {
    final clock = Stopwatch()..start();
    final known = _cache ??= await _loadCache();
    final files = <File>[];
    for (final folder in await folders.load()) {
      await _collect(Directory(folder), files);
    }
    final fresh = <String, _Entry>{};
    final songs = <SongModel>[];
    final pathById = <int, String>{};
    var read = 0;
    for (var i = 0; i < files.length; i += _batch) {
      final batch = files.skip(i).take(_batch);
      final results = await Future.wait([
        for (final file in batch) _entryFor(file, known[file.path]),
      ]);
      for (final (file, entry, added, wasRead) in results.nonNulls) {
        if (wasRead) read++;
        fresh[file.path] = entry;
        final id = MusicScanner.stableIdForPath(file.path);
        pathById[id] = file.path;
        songs.add(_model(id, file.path, entry, added));
      }
    }
    _cache = fresh;
    _pathById = pathById;
    if (read > 0 || fresh.length != known.length) await _saveCache(fresh);
    DebugLog.instance.info(
      'Bibliothèque',
      'Dossiers lus : ${songs.length} morceaux, $read analysés, '
          '${clock.elapsedMilliseconds} ms',
    );
    return songs;
  }

  /// The songs behind [paths] — files or whole folders — wherever they are.
  /// What is not audio, or gone, is left out.
  Future<List<SongModel>> describe(List<String> paths) async {
    final files = <File>[];
    for (final path in paths) {
      if (await FileSystemEntity.isDirectory(path)) {
        final inside = <File>[];
        await _collect(Directory(path), inside);
        inside.sort((a, b) => a.path.compareTo(b.path));
        files.addAll(inside);
      } else if (extensions.contains(p.extension(path).toLowerCase())) {
        files.add(File(path));
      }
    }
    final songs = <SongModel>[];
    for (var i = 0; i < files.length; i += _batch) {
      final results = await Future.wait([
        for (final file in files.skip(i).take(_batch))
          _entryFor(file, _cache?[file.path]),
      ]);
      for (final (file, entry, added, _) in results.nonNulls) {
        final id = MusicScanner.stableIdForPath(file.path);
        _openedById[id] = file.path;
        songs.add(_model(id, file.path, entry, added));
      }
    }
    return songs;
  }

  /// Every audio file under [folder]. A folder that cannot be read (another
  /// user's, an unplugged drive) is skipped, never the whole scan.
  Future<void> _collect(Directory folder, List<File> into) async {
    final children = <Directory>[];
    try {
      await for (final entity in folder.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.startsWith('.') || name.startsWith(r'$')) continue;
        if (entity is Directory) children.add(entity);
        if (entity is File &&
            extensions.contains(p.extension(name).toLowerCase())) {
          into.add(entity);
        }
      }
    } on FileSystemException catch (error) {
      DebugLog.instance.warning(
        'Bibliothèque',
        'Dossier illisible, ignoré : ${folder.path}',
        error: error,
      );
    }
    for (final child in children) {
      await _collect(child, into);
    }
  }

  /// [file]'s entry — [known] when it has not changed — with when it was
  /// added (seconds) and whether it was read. Null when it is gone.
  Future<(File, _Entry, int, bool)?> _entryFor(File file, _Entry? known) async {
    final FileStat stat;
    try {
      stat = await file.stat();
    } on FileSystemException {
      return null;
    }
    if (stat.type == FileSystemEntityType.notFound) return null;
    final modified = stat.modified.millisecondsSinceEpoch;
    // Windows gives the creation date in `changed`: when the file arrived.
    final arrival = Platform.isWindows ? stat.changed : stat.modified;
    final added = arrival.millisecondsSinceEpoch ~/ 1000;
    if (known != null &&
        known.size == stat.size &&
        known.modifiedMs == modified) {
      return (file, known, added, false);
    }
    final tags = await _readTags(file.path);
    final entry = _Entry(
      size: stat.size,
      modifiedMs: modified,
      durationMs: tags.duration?.inMilliseconds,
      title: tags.title,
      artist: tags.artist,
      album: tags.album,
    );
    return (file, entry, added, true);
  }

  static Future<
    ({String? title, String? artist, String? album, Duration? duration})
  > _readTags(String path) async {
    try {
      switch (p.extension(path).toLowerCase()) {
        case '.mp3':
          final tags = await Id3Reader.readMetadata(path);
          return (
            title: tags.title,
            artist: tags.artist,
            album: tags.album,
            duration: await Mp3GaplessReader.readDuration(path),
          );
        case '.m4a':
          final tags = await M4aWriter.readMetadata(path);
          return (
            title: tags.title,
            artist: tags.artist,
            album: tags.album,
            duration: await M4aWriter.readDuration(path),
          );
        case '.flac' || '.ogg' || '.oga' || '.opus':
          final tags = await VorbisTagReader.read(path);
          return (
            title: tags.title,
            artist: tags.artist,
            album: tags.album,
            duration: tags.duration,
          );
      }
      return (
        title: null,
        artist: null,
        album: null,
        duration: await MusicScanner.probeFileDuration(path),
      );
    } on Exception catch (error) {
      DebugLog.instance.warning(
        'Bibliothèque',
        'Tags illisibles, nom de fichier affiché : $path',
        error: error,
      );
      return (title: null, artist: null, album: null, duration: null);
    }
  }

  static SongModel _model(int id, String path, _Entry entry, int added) =>
      SongModel({
        '_id': id,
        '_data': path,
        '_display_name': p.basename(path),
        '_display_name_wo_ext': p.basenameWithoutExtension(path),
        '_size': entry.size,
        'title': entry.title ?? '',
        'artist': entry.artist,
        'album': entry.album,
        'duration': entry.durationMs,
        'date_added': added,
      });

  @override
  Future<Uint8List?> queryArtwork(
    int id,
    ArtworkType type, {
    ArtworkFormat? format,
    int? size,
    int? quality,
  }) async {
    if (!_pathById.containsKey(id) && !_openedById.containsKey(id)) {
      await _scan;
    }
    final path = _pathById[id] ?? _openedById[id];
    if (path == null) return null;
    final picture = await _readPicture(path);
    if (picture == null || picture.isEmpty) return null;
    if (size == null || picture.length <= _smallPicture) return picture;
    return _shrink(picture, size);
  }

  static Future<Uint8List?> _readPicture(String path) async =>
      switch (p.extension(path).toLowerCase()) {
        '.mp3' || '.m4a' => (await Id3Reader.readFullMetadata(path)).artwork,
        '.flac' || '.ogg' || '.oga' || '.opus' =>
          (await VorbisTagReader.read(path, withPicture: true)).picture,
        _ => null,
      };

  /// [picture] no wider than [width]: a list of full-size covers would hold
  /// hundreds of megabytes. Itself when it is already small enough.
  static Future<Uint8List?> _shrink(Uint8List picture, int width) async {
    ui.ImageDescriptor? source;
    try {
      source = await ui.ImageDescriptor.encoded(
        await ui.ImmutableBuffer.fromUint8List(picture),
      );
      if (source.width <= width) return picture;
      final codec = await source.instantiateCodec(targetWidth: width);
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data?.buffer.asUint8List();
    } on Exception {
      return null; // Not an image this device can draw.
    } finally {
      source?.dispose();
    }
  }

  Future<File> _cacheFile() async {
    final root = cacheRoot ?? await getApplicationSupportDirectory();
    return File(p.join(root.path, 'desktop_library.json'));
  }

  /// The previous scan. Unreadable: everything is read again, nothing lost.
  Future<Map<String, _Entry>> _loadCache() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return {};
      final json = jsonDecode(await file.readAsString());
      if (json case {'version': _cacheVersion, 'files': final Map files}) {
        return {
          for (final MapEntry(:key, :value) in files.entries)
            '$key': ?_Entry.fromJson(value),
        };
      }
    } on Exception catch (error) {
      DebugLog.instance.warning(
        'Bibliothèque',
        'Mémoire du dernier scan illisible : tout est relu',
        error: error,
      );
    }
    return {};
  }

  Future<void> _saveCache(Map<String, _Entry> entries) async {
    try {
      await AtomicFile.writeString(
        await _cacheFile(),
        jsonEncode({
          'version': _cacheVersion,
          'files': {
            for (final MapEntry(:key, :value) in entries.entries)
              key: value.toJson(),
          },
        }),
      );
    } on Exception catch (error) {
      DebugLog.instance.warning(
        'Bibliothèque',
        'Scan non mémorisé : le prochain démarrage sera plus long',
        error: error,
      );
    }
  }
}
