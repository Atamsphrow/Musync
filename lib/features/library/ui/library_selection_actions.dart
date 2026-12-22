/// Les actions de la sélection multiple, dans la barre du haut : tout
/// sélectionner, jouer, et le reste dans ⋯.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/player/ui/open_player.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_selection_provider.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/queues_sheet.dart';
import 'package:musync/features/settings/providers/excluded_files_provider.dart';

enum _SelectionMenu { playNext, addToQueue, saveQueue, exclude }

class LibrarySelectionActions extends ConsumerWidget {
  /// Les morceaux de l'onglet affiché, pour « Tout sélectionner ».
  final List<Song> visibleSongs;

  const LibrarySelectionActions({super.key, required this.visibleSongs});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(librarySelectionProvider);
    final allSelected = visibleSongs.isNotEmpty &&
        visibleSongs.every((song) => selection.containsKey(song.filePath));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
          tooltip: allSelected ? 'Tout désélectionner' : 'Tout sélectionner',
          onPressed: () => ref
              .read(librarySelectionProvider.notifier)
              .toggleAll(visibleSongs),
        ),
        IconButton(
          icon: const Icon(Icons.play_arrow),
          tooltip: 'Jouer la sélection',
          onPressed: () => _run(context, ref, _play),
        ),
        PopupMenuButton<_SelectionMenu>(
          tooltip: 'Plus d’actions',
          onSelected: (action) => _run(context, ref, switch (action) {
            _SelectionMenu.playNext => _playNext,
            _SelectionMenu.addToQueue => _addToQueue,
            _SelectionMenu.saveQueue => _saveQueue,
            _SelectionMenu.exclude => _exclude,
          }),
          itemBuilder: (context) => const [
            PopupMenuItem(
              value: _SelectionMenu.playNext,
              child: ListTile(
                leading: Icon(Icons.queue_play_next),
                title: Text('Jouer ensuite'),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ),
            PopupMenuItem(
              value: _SelectionMenu.addToQueue,
              child: ListTile(
                leading: Icon(Icons.playlist_add),
                title: Text('Ajouter à la file'),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ),
            PopupMenuItem(
              value: _SelectionMenu.saveQueue,
              child: ListTile(
                leading: Icon(Icons.library_add),
                title: Text('Créer une file'),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ),
            PopupMenuItem(
              value: _SelectionMenu.exclude,
              child: ListTile(
                leading: Icon(Icons.block),
                title: Text('Exclure'),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Runs [action] on the selection, closes the selection, reports errors.
  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function(BuildContext, WidgetRef, List<Song>) action,
  ) async {
    final songs = ref.read(librarySelectionProvider).values.toList();
    if (songs.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action(context, ref, songs);
      ref.read(librarySelectionProvider.notifier).clear();
    } on Exception catch (e) {
      DebugLog.instance.error('Bibliothèque', 'Action de sélection', error: e);
      messenger.showSnackBar(
        const SnackBar(content: Text('Action impossible pour le moment')),
      );
    }
  }

  static Future<void> _play(
    BuildContext context,
    WidgetRef ref,
    List<Song> songs,
  ) async {
    unawaited(
      openPlayer(
        context,
        ref,
        SongRouteArgs(
          song: songs.first,
          queue: songs,
          index: 0,
          queueName: 'Sélection',
        ),
      ),
    );
  }

  static Future<void> _playNext(
    BuildContext context,
    WidgetRef ref,
    List<Song> songs,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final service = ref.read(audioPlayerServiceProvider);
    // In reverse: each one lands right after the current track, so the
    // first selected ends up first.
    for (final song in songs.reversed) {
      await service.playNext(song);
    }
    await _syncActiveQueue(ref);
    messenger.showSnackBar(
      SnackBar(content: Text('${_count(songs.length)} joué(s) ensuite')),
    );
  }

  static Future<void> _addToQueue(
    BuildContext context,
    WidgetRef ref,
    List<Song> songs,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final added = await ref.read(audioPlayerServiceProvider).addToQueue(songs);
    await _syncActiveQueue(ref);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          added == 0
              ? 'Déjà tous dans la file'
              : '${_count(added)} ajouté${added > 1 ? 's' : ''} à la file',
        ),
      ),
    );
  }

  static Future<void> _saveQueue(
    BuildContext context,
    WidgetRef ref,
    List<Song> songs,
  ) =>
      createQueueFromSongs(context, ref, songs);

  static Future<void> _exclude(
    BuildContext context,
    WidgetRef ref,
    List<Song> songs,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final excluded = ref.read(excludedFilesProvider.notifier);
    final paths = [for (final s in songs) s.filePath];
    await excluded.addAll(paths);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '${_count(songs.length)} exclu${songs.length > 1 ? 's' : ''} '
            'de la bibliothèque',
          ),
          action: SnackBarAction(
            label: 'Annuler',
            onPressed: () => unawaited(excluded.removeAll(paths)),
          ),
        ),
      );
  }

  /// Keeps the active named queue an exact copy of the player's queue.
  static Future<void> _syncActiveQueue(WidgetRef ref) async {
    try {
      await ref.read(namedQueuesProvider.notifier).syncActiveFromPlayer();
    } on Exception {
      // Best-effort: the queue change itself already happened.
    }
  }

  static String _count(int n) => n > 1 ? '$n morceaux' : '1 morceau';
}
