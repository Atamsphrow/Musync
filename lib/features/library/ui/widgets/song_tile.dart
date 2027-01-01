import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/ui/desktop_song_row.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/library/ui/widgets/song_artwork.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/settings/providers/excluded_files_provider.dart';

/// Actions of the tile's ⋯ menu.
enum _TileMenu { playNext, exclude }

/// Exact height of every [SongTile]: 3 + 3 outer padding, 8 + 8 inner
/// padding, and a 48 px content row at the default text scale (artwork and
/// buttons are 48 px tall, the two single-line texts stay below that).
///
/// At a larger system font the texts grow past 48 px, so the row is sized
/// for a 1.3x font (texts ≈ 55 px) and the tile clamps its own text scaling
/// to 1.3x: beyond that the text stops growing instead of clipping inside
/// the fixed extent. The library list uses this as its fixed item extent,
/// so jumping to a row by index is exact — no estimation, no drift down a
/// long list.
const double kSongTileHeight = 78.0;

/// Height of a row of the song lists here: the tile's, or the denser PC row's.
double get songRowExtent => isDesktop ? kDesktopRowHeight : kSongTileHeight;

class SongTile extends ConsumerWidget {
  final Song song;
  final VoidCallback onTap;

  /// Lyrics state, shown as a badge. Null hides it — for the places that list
  /// songs without having resolved their tags, like the player queue.
  final LyricsStatus? status;

  /// Temporary "look here" outline, used by the mini player's long-press when
  /// it jumps to the playing track. Painted inside the tile so the fixed
  /// [kSongTileHeight] never changes.
  final bool highlighted;

  /// A short count shown before the duration — the number of listens in
  /// « Les plus écoutés » — read out as [badgeLabel]. Null shows nothing.
  final String? badge;
  final String? badgeLabel;

  /// The verse a library search found this song by, shown in place of the
  /// album when the title and artist did not match. Null shows the album.
  final String? lyricsMatch;

  /// Opens or extends the library's multiple selection. Null: no long press.
  final VoidCallback? onLongPress;

  /// Null outside a selection; true/false while one is open — the artwork
  /// then gives way to a check mark and the ⋯ menu to nothing.
  final bool? selected;

  const SongTile({
    super.key,
    required this.song,
    required this.onTap,
    this.status,
    this.highlighted = false,
    this.badge,
    this.badgeLabel,
    this.lyricsMatch,
    this.onLongPress,
    this.selected,
  });

  static String formatDuration(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    // 75 min is 1:15:00, not 15:00: hours are shown once they exist.
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isDesktop) {
      return DesktopSongRow(
        song: song,
        onTap: onTap,
        status: status,
        highlighted: highlighted,
        badge: badge,
        badgeLabel: badgeLabel,
        lyricsMatch: lyricsMatch,
        onSelect: onLongPress,
        selected: selected,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // Only the null/non-null transition used to rebuild the whole screen;
    // here only the id match matters, so a track change rebuilds just the
    // two rows it touches.
    final isCurrent =
        ref.watch(currentSongProvider.select((s) => s?.id == song.id));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Material(
        color: selected == true
            ? scheme.secondaryContainer
            : highlighted
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : scheme.surfaceContainerLow,
        // A shape replaces borderRadius when both are set; keep the rounded
        // corners in both branches.
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: highlighted
              ? BorderSide(color: scheme.primary, width: 2)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          selected: selected,
          child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                if (selected != null)
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: Icon(
                      selected!
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 28,
                      color: selected! ? scheme.primary : scheme.outline,
                    ),
                  )
                else
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SongArtwork(
                    songId: song.id,
                    placeholder: Container(
                      width: 48,
                      height: 48,
                      color: scheme.surfaceContainerHighest,
                      child: Icon(
                        Icons.music_note,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  // The two text lines are what outgrows the fixed row at a
                  // large system font: cap their scaling at 1.3x (the row
                  // is sized for that) instead of clipping them.
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.3,
                    child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyLarge?.copyWith(
                          color:
                              isCurrent ? scheme.primary : scheme.onSurface,
                          fontWeight:
                              isCurrent ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      if (lyricsMatch case final verse?)
                        Text(
                          '${song.artist} • « $verse »',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          semanticsLabel:
                              '${song.artist}, paroles : « $verse »',
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.primary,
                            fontStyle: FontStyle.italic,
                          ),
                        )
                      else
                        Text(
                          '${song.artist} • ${song.album}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                    ),
                  ),
                ),
                if (status != null) ...[
                  const SizedBox(width: 10),
                  LyricsStatusBadge(status: status!),
                ],
                if (isCurrent) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.graphic_eq_rounded,
                    size: 18,
                    color: scheme.primary,
                    semanticLabel: 'Lecture en cours',
                  ),
                ],
                if (badge != null) ...[
                  const SizedBox(width: 10),
                  Tooltip(
                    message: badgeLabel ?? badge!,
                    child: Semantics(
                      label: badgeLabel,
                      excludeSemantics: badgeLabel != null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          badge!,
                          style: textTheme.labelMedium?.copyWith(
                            color: scheme.onSecondaryContainer,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 10),
                Text(
                  formatDuration(song.duration),
                  style: textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (selected == null)
                PopupMenuButton<_TileMenu>(
                  icon: Icon(
                    Icons.more_vert,
                    color: scheme.onSurfaceVariant,
                  ),
                  iconSize: 20,
                  tooltip: 'Options',
                  padding: EdgeInsets.zero,
                  onSelected: (value) => _onMenuSelected(context, ref, value),
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: _TileMenu.playNext,
                      child: ListTile(
                        leading: Icon(Icons.queue_music),
                        title: Text('Jouer ensuite'),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                    ),
                    PopupMenuItem(
                      value: _TileMenu.exclude,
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
            ),
          ),
        ),
        ),
      ),
    );
  }

  Future<void> _onMenuSelected(
    BuildContext context,
    WidgetRef ref,
    _TileMenu value,
  ) async {
    // onSelected takes a void callback, so this Future's errors would
    // otherwise go unhandled. Catch them here and tell the user.
    try {
      switch (value) {
        case _TileMenu.exclude:
          await excludeSong(context, ref, song);
        case _TileMenu.playNext:
          await playSongNext(context, ref, song);
      }
    } catch (e) {
      DebugLog.instance.error(
        'Bibliothèque',
        'Action du menu impossible',
        error: e,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Action impossible pour le moment'),
          ),
        );
      }
    }
  }
}

/// Hides this file from the library — the rest of its folder untouched —
/// with an « Annuler » that puts it back. Réglages › Bibliothèque lists
/// the excluded files too.
Future<void> excludeSong(BuildContext context, WidgetRef ref, Song song) async {
  // Captured before the await: the rescan removes this tile.
  final messenger = ScaffoldMessenger.of(context);
  final excluded = ref.read(excludedFilesProvider.notifier);
  await excluded.add(song.filePath);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('« ${song.title} » exclu de la bibliothèque'),
        action: SnackBarAction(
          label: 'Annuler',
          onPressed: () => unawaited(excluded.remove(song.filePath)),
        ),
      ),
    );
}

/// Queues [song] right after the one playing, and says so.
Future<void> playSongNext(
  BuildContext context,
  WidgetRef ref,
  Song song,
) async {
  final queued = await ref.read(audioPlayerServiceProvider).playNext(song);
  // The row can be gone by now (scrolled away): its `ref` would throw.
  if (!context.mounted) return;
  if (queued) {
    // F6 hook: mirrors the player's queue into the active named queue, so
    // the named queue stays an exact snapshot after a play-next.
    try {
      await ref.read(namedQueuesProvider.notifier).syncActiveFromPlayer();
    } catch (_) {
      // Best-effort: the queue mutation itself already succeeded.
    }
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        queued
            ? '« ${song.title} » sera joué ensuite'
            : '« ${song.title} » est déjà en cours de lecture',
      ),
    ),
  );
}

/// Icon standing for a lyrics state. Shared with the catalogue's empty states so
/// the same idea never gets two different pictures.
IconData lyricsStatusIcon(LyricsStatus status) => switch (status) {
  LyricsStatus.none => Icons.music_note_outlined,
  LyricsStatus.plain => Icons.notes_rounded,
  LyricsStatus.synced => Icons.lyrics_rounded,
};

/// One-glance marker of what a track already carries.
///
/// The icon and the colour say the same thing on purpose: colour alone would
/// leave the distinction invisible to anyone who can't separate these hues, and
/// the tooltip spells it out for screen readers.
class LyricsStatusBadge extends StatelessWidget {
  final LyricsStatus status;

  const LyricsStatusBadge({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final color = switch (status) {
      LyricsStatus.none => scheme.onSurfaceVariant.withValues(alpha: 0.55),
      LyricsStatus.plain => scheme.tertiary,
      LyricsStatus.synced => scheme.primary,
    };

    return Tooltip(
      message: lyricsStatusDescription(status),
      child: Icon(lyricsStatusIcon(status), size: 18, color: color),
    );
  }
}
