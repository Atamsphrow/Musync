import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/named_queue.dart';
import 'package:musync/features/player/data/queue_store.dart';
import 'package:musync/features/player/providers/player_provider.dart';

/// Id of the queue that always exists and can never be deleted.
const String kDefaultQueueId = 'main';

/// Name given to the default queue. Renamable by the user, like any queue.
const String kDefaultQueueName = 'File principale';

/// Immutable view of the queues the user manages.
class NamedQueuesState {
  final List<NamedQueue> queues;
  final String activeId;
  final bool loaded;

  const NamedQueuesState({
    this.queues = const [],
    this.activeId = kDefaultQueueId,
    this.loaded = false,
  });

  NamedQueue? get active {
    for (final q in queues) {
      if (q.id == activeId) return q;
    }
    return null;
  }

  NamedQueuesState copyWith({
    List<NamedQueue>? queues,
    String? activeId,
    bool? loaded,
  }) {
    return NamedQueuesState(
      queues: queues ?? this.queues,
      activeId: activeId ?? this.activeId,
      loaded: loaded ?? this.loaded,
    );
  }
}

final namedQueuesProvider =
    NotifierProvider<NamedQueuesController, NamedQueuesState>(
  NamedQueuesController.new,
);

/// Owns the named playback queues: create, rename, delete, activate.
///
/// A queue is a snapshot — activating it reloads that snapshot into the
/// player via [AudioPlayerService.playSong]. While a queue is active, the
/// provider keeps its stored index in step with the player's current index,
/// so re-activating a queue later resumes where playback actually left off
/// rather than where the snapshot was taken.
/// How many automatic queues (lists played, see
/// [NamedQueuesController.remember]) are kept.
const int kMaxAutoQueues = 10;

/// [queues] with only the last [kMaxAutoQueues] automatic ones — the oldest
/// go first, never [keep]. Queues the user made are left alone.
List<NamedQueue> pruneAutoQueues(List<NamedQueue> queues, {String? keep}) {
  final autos = [for (final q in queues) if (q.auto) q];
  var excess = autos.length - kMaxAutoQueues;
  if (excess <= 0) return queues;
  final drop = <String>{};
  for (final q in autos) {
    if (excess == 0) break;
    if (q.id == keep) continue;
    drop.add(q.id);
    excess--;
  }
  return [for (final q in queues) if (!drop.contains(q.id)) q];
}

class NamedQueuesController extends Notifier<NamedQueuesState> {
  final QueueStore _store = QueueStore();

  /// Serializes mutations against the initial load and against each other.
  Future<void> _gate = Future.value();

  @override
  NamedQueuesState build() {
    // Through the gate: a mutation queued during the initial load used to
    // be overwritten by `_load` when it landed, then persisted — a silent
    // loss. Mutations now run after the load.
    unawaited(_serialized(_load));
    // Keep the active queue's stored index honest while it plays. The
    // player's index is authoritative: the stored one is only a resume
    // position for later activations.
    ref.listen<AsyncValue<int?>>(currentIndexProvider, (previous, next) {
      final index = next.value;
      if (index == null || index < 0) return;
      final current = state;
      final active = current.active;
      if (active == null || active.isEmpty) return;
      // The stored marker only says which queue was activated last — the
      // resume position must follow the player's index only while the
      // player is actually playing this queue's songs. Without this, a
      // library session would silently rewrite another queue's resume
      // position.
      if (!_sameSongs(
        active.songs,
        ref.read(audioPlayerServiceProvider).queue,
      )) {
        return;
      }
      if (index >= active.length || index == active.currentIndex) return;
      final updated = active.copyWith(currentIndex: index);
      state = current.copyWith(
        queues: [
          for (final q in current.queues) q.id == active.id ? updated : q,
        ],
      );
      unawaited(_persist());
    });
    return const NamedQueuesState();
  }

  /// Whether the player is right now playing [queue]'s songs.
  ///
  /// Order-insensitive: reordering the live queue does not stop it from
  /// being "the" queue. This — not the stored [activeId] — is what the
  /// "Active" badge shows: the stored marker would keep lying after
  /// playback starts from anywhere else (library, search, AI tools).
  bool isPlaying(NamedQueue queue) =>
      _sameSongs(queue.songs, ref.read(audioPlayerServiceProvider).queue);

  /// Same songs, any order. Empty never matches: an activated-but-empty
  /// queue has nothing playing. Multiplicities count: `[1, 1, 2]` is not
  /// the same queue as `[1, 2, 3]`, even though every id of the first
  /// appears in the second.
  static bool _sameSongs(List<Song> a, List<Song> b) {
    if (a.isEmpty || a.length != b.length) return false;
    final countsA = <int, int>{};
    for (final s in a) {
      countsA[s.id] = (countsA[s.id] ?? 0) + 1;
    }
    final countsB = <int, int>{};
    for (final s in b) {
      countsB[s.id] = (countsB[s.id] ?? 0) + 1;
    }
    if (countsA.length != countsB.length) return false;
    for (final entry in countsA.entries) {
      if (countsB[entry.key] != entry.value) return false;
    }
    return true;
  }

  Future<void> _load() async {
    final stored = await _store.load();
    var queues = stored.queues;
    // Only persist when the load actually changed something: an
    // unconditional write rewrote the file at every startup.
    var changed = false;
    if (!queues.any((q) => q.id == kDefaultQueueId)) {
      queues = [
        const NamedQueue(id: kDefaultQueueId, name: kDefaultQueueName),
        ...queues,
      ];
      changed = true;
    }
    var activeId = stored.activeId;
    if (activeId == null || !queues.any((q) => q.id == activeId)) {
      activeId = kDefaultQueueId;
      changed = true;
    }
    state = NamedQueuesState(
      queues: List.unmodifiable(queues),
      activeId: activeId,
      loaded: true,
    );
    if (changed) await _persist();
  }

  Future<void> _persist() =>
      _store.save(state.queues, state.activeId);

  /// Runs [action] after the previous mutation finished, so overlapping UI
  /// taps cannot interleave two writes and lose one.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _gate.then((_) => action());
    _gate = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// Creates a queue capturing the player's current queue and position.
  /// Returns the new queue's id. A name already in use gets a numeric
  /// suffix rather than failing or colliding.
  Future<String> create(String name) => _serialized(() async {
        final trimmed = name.trim();
        final service = ref.read(audioPlayerServiceProvider);
        final queue = NamedQueue(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          name: _uniqueName(trimmed.isEmpty ? 'Nouvelle file' : trimmed),
          songs: List.of(service.queue),
          currentIndex: service.currentIndex,
        );
        state = state.copyWith(queues: [...state.queues, queue]);
        await _persist();
        return queue.id;
      });

  /// Creates a queue from an arbitrary song list (search results, a folder,
  /// …) instead of the player's current queue. Playback starts at the first
  /// song. Returns the new queue's id.
  Future<String> createFromSongs(String name, List<Song> songs) =>
      _serialized(() async {
        final trimmed = name.trim();
        final queue = NamedQueue(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          name: _uniqueName(trimmed.isEmpty ? 'Nouvelle file' : trimmed),
          songs: List.of(songs),
          currentIndex: 0,
        );
        state = state.copyWith(queues: [...state.queues, queue]);
        await _persist();
        return queue.id;
      });

  /// Renames a queue. Returns false when the name is blank or the queue
  /// does not exist.
  Future<bool> rename(String id, String name) => _serialized(() async {
        final trimmed = name.trim();
        if (trimmed.isEmpty) return false;
        final current = state;
        final index = current.queues.indexWhere((q) => q.id == id);
        if (index < 0) return false;
        if (current.queues[index].name == trimmed) return true;
        final renamed = current.queues[index].copyWith(
          name: _uniqueName(trimmed, exceptId: id),
        );
        final queues = List<NamedQueue>.of(current.queues);
        queues[index] = renamed;
        state = current.copyWith(queues: List.unmodifiable(queues));
        await _persist();
        return true;
      });

  /// Deletes a queue. The default queue can never be deleted; deleting the
  /// active queue falls back to the default one. Returns false when the id
  /// is the default queue or unknown.
  Future<bool> delete(String id) => _serialized(() async {
        if (id == kDefaultQueueId) return false;
        final current = state;
        if (!current.queues.any((q) => q.id == id)) return false;
        final queues =
            current.queues.where((q) => q.id != id).toList(growable: false);
        final activeId =
            current.activeId == id ? kDefaultQueueId : current.activeId;
        state = current.copyWith(
          queues: List.unmodifiable(queues),
          activeId: activeId,
        );
        await _persist();
        return true;
      });

  /// Makes [id] the active queue and reloads its snapshot into the player.
  ///
  /// An empty queue only switches the active marker: there is nothing to
  /// load and playback is left untouched. A non-empty queue starts its
  /// resume track through the existing `playSong` path, so artwork warmup,
  /// the media notification and the current-song stream all behave exactly
  /// like a normal play. Re-activating the queue that is already active
  /// is a no-op: it used to return the target and restart the current
  /// track from its resume index.
  Future<void> activate(String id) async {
    final queue = await _serialized(() async {
      final current = state;
      NamedQueue? target;
      for (final q in current.queues) {
        if (q.id == id) {
          target = q;
          break;
        }
      }
      if (target == null || target.id == current.activeId) return null;
      state = current.copyWith(activeId: target.id);
      await _persist();
      return target;
    });
    if (queue == null || queue.isEmpty) return;
    final songs = List<Song>.of(queue.songs);
    final index = queue.resumeIndex;
    await ref
        .read(audioPlayerServiceProvider)
        .playSong(songs[index], queue: songs, index: index);
  }

  /// Replaces a queue's snapshot with the player's current queue and
  /// position. Returns false when the queue does not exist.
  Future<bool> replaceWithCurrent(String id) => _serialized(() async {
        final current = state;
        final index = current.queues.indexWhere((q) => q.id == id);
        if (index < 0) return false;
        final service = ref.read(audioPlayerServiceProvider);
        final queues = List<NamedQueue>.of(current.queues);
        queues[index] = queues[index].copyWith(
          songs: List.of(service.queue),
          currentIndex: service.currentIndex,
        );
        state = current.copyWith(queues: List.unmodifiable(queues));
        await _persist();
        return true;
      });

  /// Copies the player's current queue and position into the active queue,
  /// then persists. The player is authoritative after a reorder, a remove
  /// or a play-next: without this, activating the queue later would restore
  /// the stale snapshot taken before the edit.
  Future<void> syncActiveFromPlayer() => _serialized(() async {
        final current = state;
        final active = current.active;
        if (active == null) return;
        final service = ref.read(audioPlayerServiceProvider);
        final queues = List<NamedQueue>.of(current.queues);
        final index = queues.indexWhere((q) => q.id == active.id);
        if (index < 0) return;
        queues[index] = queues[index].copyWith(
          songs: List.of(service.queue),
          currentIndex: service.currentIndex,
        );
        state = current.copyWith(queues: List.unmodifiable(queues));
        await _persist();
      });

  /// A list was just played as the queue: keep it among the saved queues,
  /// named after where it came from ([name] : « Synchronisées », « Mot à mot
  /// juice », « Récents »…), and make it the active one so the edits that
  /// follow (play next, reorder) land in it.
  ///
  /// - The same songs already saved (in any order): that queue becomes the
  ///   active one again — no duplicate.
  /// - An automatic queue of the same name: refreshed with these songs.
  /// - Otherwise a new automatic queue. Only the last [kMaxAutoQueues]
  ///   automatic queues are kept, the oldest goes; a queue the user created
  ///   is never removed.
  Future<void> remember(String name, List<Song> songs, {int index = 0}) =>
      _serialized(() async {
        if (songs.isEmpty) return;
        final current = state;
        final trimmed = name.trim().isEmpty ? 'Lecture' : name.trim();
        final at = index.clamp(0, songs.length - 1);
        var queues = List<NamedQueue>.of(current.queues);

        NamedQueue? existing;
        for (final q in queues) {
          if (_sameSongs(q.songs, songs)) {
            existing = q;
            break;
          }
        }
        if (existing != null) {
          final refreshed = existing.copyWith(currentIndex: at);
          if (existing.auto) {
            // Most recent last: it is the one played now.
            queues
              ..remove(existing)
              ..add(refreshed);
          } else {
            queues[queues.indexOf(existing)] = refreshed;
          }
          state = current.copyWith(
            queues: List.unmodifiable(queues),
            activeId: existing.id,
          );
          await _persist();
          return;
        }

        NamedQueue? sameName;
        for (final q in queues) {
          if (q.auto && q.name.toLowerCase() == trimmed.toLowerCase()) {
            sameName = q;
            break;
          }
        }
        final NamedQueue entry;
        if (sameName != null) {
          queues.remove(sameName);
          entry = sameName.copyWith(songs: List.of(songs), currentIndex: at);
        } else {
          entry = NamedQueue(
            id: DateTime.now().microsecondsSinceEpoch.toString(),
            name: _uniqueName(trimmed),
            songs: List.of(songs),
            currentIndex: at,
            auto: true,
          );
        }
        queues.add(entry);
        queues = pruneAutoQueues(queues, keep: entry.id);
        state = current.copyWith(
          queues: List.unmodifiable(queues),
          activeId: entry.id,
        );
        await _persist();
      });

  String _uniqueName(String base, {String? exceptId}) {
    final taken = {
      for (final q in state.queues)
        if (q.id != exceptId) q.name.toLowerCase(),
    };
    if (!taken.contains(base.toLowerCase())) return base;
    var n = 2;
    while (taken.contains('${base.toLowerCase()} ($n)')) {
      n++;
    }
    return '$base ($n)';
  }
}
