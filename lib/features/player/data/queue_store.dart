import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/utils/unreadable_file.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/named_queue.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

/// What the store gives back.
typedef StoredQueues = ({List<NamedQueue> queues, String? activeId});

/// Persists the named queues in their own folder: a small index (names,
/// order, positions, active queue) and one file per song list.
///
/// They used to be a single document in SharedPreferences, rewritten whole
/// at every track change — megabytes, with ten queues of 1500 songs. Now a
/// track change writes the index only, and a song list is written only when
/// it is a new one. Corrupt entries are dropped, never thrown: a bad write
/// must not wipe every queue the user built.
///
/// The old document is read once, moved here, then removed. It is also the
/// fallback when the folder cannot be written.
class QueueStore {
  static const String _queuesKey = 'named_queues_v1';
  static const String _activeKey = 'named_queues_active_v1';

  /// Overridable so tests do not need `path_provider`.
  final Directory? root;

  QueueStore({this.root});

  final Lock _lock = Lock();

  /// The song list each file on disk holds, by queue id.
  final Map<String, List<Song>> _written = {};

  Future<Directory> _dir() async {
    final base = root ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}queues');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static File _index(Directory dir) =>
      File('${dir.path}${Platform.pathSeparator}index.json');

  static File _songs(Directory dir, String id) => File(
    '${dir.path}${Platform.pathSeparator}'
    'songs_${Uri.encodeComponent(id)}.json',
  );

  /// Returns the stored queues and the active queue id. The caller decides
  /// what to do when the list is empty (the provider recreates the default
  /// queue) or when the active id no longer matches a queue.
  Future<StoredQueues> load() => _lock.synchronized(() async {
    final prefs = await SharedPreferences.getInstance();
    // Present only before the move, or when the folder could not be
    // written since: either way it is the newest state.
    final legacy = prefs.getString(_queuesKey);
    if (legacy != null) {
      final stored = (
        queues: _decodeLegacy(legacy),
        activeId: prefs.getString(_activeKey),
      );
      if (stored.queues.isNotEmpty) {
        await _save(stored.queues, stored.activeId ?? '');
      }
      return stored;
    }
    try {
      return await _loadFiles(await _dir());
    } on MissingPluginException {
      return (queues: const <NamedQueue>[], activeId: null);
    } on FileSystemException catch (error) {
      DebugLog.instance.error('Files', 'Files illisibles', error: error);
      return (queues: const <NamedQueue>[], activeId: null);
    }
  });

  Future<StoredQueues> _loadFiles(Directory dir) async {
    final index = _index(dir);
    if (!await index.exists()) {
      return (queues: const <NamedQueue>[], activeId: null);
    }
    final Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(await index.readAsString()) as Map<String, dynamic>;
    } catch (error) {
      await setAsideUnreadable(index, 'Files', error);
      return (queues: const <NamedQueue>[], activeId: null);
    }
    final queues = <NamedQueue>[];
    final entries = decoded['queues'];
    for (final entry in entries is List ? entries : const <Object?>[]) {
      if (entry is! Map<String, dynamic>) continue;
      try {
        final head = NamedQueue.fromJson(entry);
        if (!head.isValid) continue;
        final songs = await _loadSongs(dir, head.id);
        _written[head.id] = songs;
        queues.add(head.copyWith(songs: songs));
      } catch (_) {
        // Corrupt entry: dropped, never thrown.
      }
    }
    final active = decoded['activeId'];
    return (queues: queues, activeId: active is String ? active : null);
  }

  Future<List<Song>> _loadSongs(Directory dir, String id) async {
    final file = _songs(dir, id);
    if (!await file.exists()) return const [];
    try {
      return NamedQueue.songsFromJson(jsonDecode(await file.readAsString()));
    } catch (error) {
      await setAsideUnreadable(file, 'Files', error);
      return const [];
    }
  }

  static List<NamedQueue> _decodeLegacy(String raw) {
    final queues = <NamedQueue>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return queues;
      for (final entry in decoded) {
        if (entry is! Map<String, dynamic>) continue;
        // Per entry, not around the loop: one queue with a wrong-typed
        // field throws inside `fromJson`, and a global catch used to drop
        // every queue with it.
        try {
          final queue = NamedQueue.fromJson(entry);
          if (queue.isValid) queues.add(queue);
        } catch (_) {
          // Corrupt entry: dropped, never thrown.
        }
      }
    } catch (_) {
      // Corrupt document: start empty; the provider recreates the default
      // queue on top of this.
    }
    return queues;
  }

  Future<void> save(List<NamedQueue> queues, String activeId) =>
      _lock.synchronized(() => _save(queues, activeId));

  Future<void> _save(List<NamedQueue> queues, String activeId) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await _saveFiles(await _dir(), queues, activeId);
      if (prefs.containsKey(_queuesKey)) {
        await prefs.remove(_queuesKey);
        await prefs.remove(_activeKey);
      }
      return;
    } on MissingPluginException {
      // No such folder here (tests): the single document.
    } on FileSystemException catch (error) {
      DebugLog.instance.error(
        'Files',
        'Dossier des files impossible à écrire : enregistrées autrement',
        error: error,
      );
    }
    await prefs.setString(
      _queuesKey,
      jsonEncode([for (final q in queues) q.toJson()]),
    );
    await prefs.setString(_activeKey, activeId);
  }

  Future<void> _saveFiles(
    Directory dir,
    List<NamedQueue> queues,
    String activeId,
  ) async {
    // The lists first: an index never names songs that are not there.
    for (final q in queues) {
      if (identical(_written[q.id], q.songs)) continue;
      await AtomicFile.writeString(
        _songs(dir, q.id),
        jsonEncode(q.songsToJson()),
      );
      _written[q.id] = q.songs;
    }
    await AtomicFile.writeString(
      _index(dir),
      jsonEncode({
        'activeId': activeId,
        'queues': [for (final q in queues) q.toJson(withSongs: false)],
      }),
    );
    final kept = {for (final q in queues) q.id};
    final gone = [
      for (final id in _written.keys)
        if (!kept.contains(id)) id,
    ];
    for (final id in gone) {
      _written.remove(id);
      try {
        await _songs(dir, id).delete();
      } on FileSystemException {
        // Only disk space: nothing names it any more.
      }
    }
  }
}
