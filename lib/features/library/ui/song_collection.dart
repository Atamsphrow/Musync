/// A plain list of tracks with « Tout lire » / « Aléatoire » on top — the
/// body of the Favoris and Historique views.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/player/ui/open_player.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/ui/play_actions.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';

/// The list itself: a header (count, Tout lire, Aléatoire) and one
/// [SongTile] per track. A tap plays the list from that track.
class SongCollectionList extends ConsumerWidget {
  const SongCollectionList({
    super.key,
    required this.songs,
    this.empty,
    this.badgeFor,
    this.queueName,
  });

  final List<Song> songs;

  /// The name the list is kept under among the queues when it is played.
  final String? queueName;

  /// A count to show on each row (see [SongTile.badge]): the short text and
  /// its spoken form, or null for none.
  final ({String badge, String label})? Function(Song song)? badgeFor;

  /// Shown instead of the list when [songs] is empty.
  final Widget? empty;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (songs.isEmpty) {
      return empty ?? const SizedBox.shrink();
    }
    final textTheme = Theme.of(context).textTheme;
    final count = songs.length;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: SizedBox(
            height: 56,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: isDesktop ? 24 : 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$count morceau${count > 1 ? 'x' : ''}',
                      style: textTheme.bodySmall,
                    ),
                  ),
                  PlaySongsButtons(songs: songs, queueName: queueName),
                ],
              ),
            ),
          ),
        ),
        SliverFixedExtentList.builder(
          itemExtent: songRowExtent,
          itemCount: count,
          itemBuilder: (context, index) => SongTile(
            song: songs[index],
            badge: badgeFor?.call(songs[index])?.badge,
            badgeLabel: badgeFor?.call(songs[index])?.label,
            onTap: () => openPlayer(
              context,
              ref,
              SongRouteArgs(
                song: songs[index],
                queue: songs,
                index: index,
                queueName: queueName,
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}

/// The centred icon-and-text an empty collection shows.
class CollectionEmptyState extends StatelessWidget {
  const CollectionEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 20),
            Text(
              title,
              textAlign: TextAlign.center,
              style: textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
