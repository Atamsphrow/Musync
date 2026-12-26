/// PC : une ligne de morceau, en colonnes — titre et artiste, album,
/// paroles, durée.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/ui/action_menu.dart';
import 'package:musync/features/desktop/ui/framed_cover.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/favorites_provider.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';
import 'package:musync/features/player/providers/player_provider.dart';

/// Exact height of every row: the lists use it as their fixed extent.
const double kDesktopRowHeight = 56;

/// Under this width the album goes back under the title.
const double _albumColumnFrom = 620;

/// See [SongTile], which this replaces on a PC, for the shared parameters.
class DesktopSongRow extends ConsumerStatefulWidget {
  const DesktopSongRow({
    super.key,
    required this.song,
    required this.onTap,
    this.status,
    this.highlighted = false,
    this.badge,
    this.badgeLabel,
    this.lyricsMatch,
    this.onSelect,
    this.selected,
  });

  final Song song;
  final VoidCallback onTap;
  final LyricsStatus? status;
  final bool highlighted;
  final String? badge;
  final String? badgeLabel;
  final String? lyricsMatch;

  /// Adds the row to the multiple selection, or removes it.
  final VoidCallback? onSelect;
  final bool? selected;

  @override
  ConsumerState<DesktopSongRow> createState() => _DesktopSongRowState();
}

class _DesktopSongRowState extends ConsumerState<DesktopSongRow> {
  bool _hovered = false;

  void _onTap() {
    final select = widget.onSelect;
    final keys = HardwareKeyboard.instance;
    if (select != null && (keys.isControlPressed || keys.isMetaPressed)) {
      select();
      return;
    }
    widget.onTap();
  }

  void _openMenu(Offset position) {
    final song = widget.song;
    final isFavorite = ref.read(favoritesProvider).contains(song.filePath);
    unawaited(
      showActionMenu(context, position, [
        MenuAction(
          Icons.queue_music,
          'Jouer ensuite',
          () => unawaited(playSongNext(context, ref, song)),
        ),
        MenuAction(
          isFavorite ? Icons.heart_broken_outlined : Icons.favorite_border,
          isFavorite ? 'Retirer des favoris' : 'Ajouter aux favoris',
          () => unawaited(ref.read(favoritesProvider.notifier).toggle(song)),
        ),
        if (widget.onSelect case final select?)
          MenuAction(
            Icons.check_circle_outline,
            widget.selected == true ? 'Désélectionner' : 'Sélectionner',
            select,
          ),
        null,
        ...songToolActions(ref, song),
        null,
        MenuAction(
          Icons.block,
          'Exclure de la bibliothèque',
          () => unawaited(excludeSong(context, ref, song)),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isCurrent = ref.watch(
      currentSongProvider.select((s) => s?.id == widget.song.id),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      child: Material(
        color: widget.selected == true
            ? scheme.secondaryContainer
            : widget.highlighted
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : isCurrent
            ? scheme.primary.withValues(alpha: 0.10)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          // The cover's 6 plus the 7 around it.
          borderRadius: BorderRadius.circular(13),
          side: widget.highlighted
              ? BorderSide(color: scheme.primary, width: 2)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          selected: widget.selected,
          child: InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: _onTap,
            onLongPress: widget.onSelect,
            onSecondaryTapUp: (details) => _openMenu(details.globalPosition),
            onHover: (hovered) => setState(() => _hovered = hovered),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(7, 0, 4, 0),
              child: LayoutBuilder(
                builder: (context, constraints) => _columns(
                  context,
                  isCurrent: isCurrent,
                  wide: constraints.maxWidth >= _albumColumnFrom,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _columns(
    BuildContext context, {
    required bool isCurrent,
    required bool wide,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final quiet = textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: Row(
        children: [
          _Lead(
            song: widget.song,
            selected: widget.selected,
            hovered: _hovered,
            isCurrent: isCurrent,
          ),
          const SizedBox(width: 14),
          Expanded(
            flex: 5,
            child: _Titles(
              song: widget.song,
              isCurrent: isCurrent,
              lyricsMatch: widget.lyricsMatch,
              withAlbum: !wide,
            ),
          ),
          if (wide) ...[
            const SizedBox(width: 16),
            Expanded(
              flex: 3,
              child: Text(
                widget.song.album,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: quiet,
              ),
            ),
          ],
          if (widget.badge case final badge?)
            Tooltip(
              message: widget.badgeLabel ?? badge,
              child: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Text(
                  badge,
                  semanticsLabel: widget.badgeLabel,
                  style: textTheme.labelLarge?.copyWith(
                    color: scheme.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          if (widget.status case final status?) ...[
            const SizedBox(width: 12),
            LyricsStatusBadge(status: status),
          ],
          SizedBox(
            width: 64,
            child: Text(
              SongTile.formatDuration(widget.song.duration),
              textAlign: TextAlign.end,
              style: quiet?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 4),
          Builder(
            builder: (context) => IconButton(
              // Quiet until the row is pointed at; always there for the
              // keyboard and for touch screens.
              color: scheme.onSurfaceVariant.withValues(
                alpha: _hovered ? 1 : 0.35,
              ),
              iconSize: 20,
              icon: const Icon(Icons.more_horiz),
              tooltip: 'Options',
              onPressed: () => _openMenu(menuAnchor(context)),
            ),
          ),
        ],
      ),
    );
  }
}

/// The cover — or the check mark of a selection. Pointing at the row turns
/// it into the play button it is.
class _Lead extends StatelessWidget {
  const _Lead({
    required this.song,
    required this.selected,
    required this.hovered,
    required this.isCurrent,
  });

  static const double _size = 40;

  final Song song;
  final bool? selected;
  final bool hovered;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (selected case final selected?) {
      return SizedBox.square(
        dimension: _size,
        child: Icon(
          selected ? Icons.check_circle : Icons.radio_button_unchecked,
          color: selected ? scheme.primary : scheme.outline,
        ),
      );
    }
    return SizedBox.square(
      dimension: _size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          FramedThumbnail(songId: song.id, size: _size, radius: 6),
          AnimatedOpacity(
            opacity: hovered || isCurrent ? 1 : 0,
            duration: const Duration(milliseconds: 120),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(
                isCurrent && !hovered
                    ? Icons.graphic_eq_rounded
                    : Icons.play_arrow_rounded,
                size: 24,
                color: Colors.white,
                semanticLabel: isCurrent ? 'Lecture en cours' : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Titles extends StatelessWidget {
  const _Titles({
    required this.song,
    required this.isCurrent,
    required this.lyricsMatch,
    required this.withAlbum,
  });

  final Song song;
  final bool isCurrent;
  final String? lyricsMatch;
  final bool withAlbum;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final verse = lyricsMatch;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          song.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: textTheme.bodyLarge?.copyWith(
            fontSize: 15,
            height: 1.3,
            color: isCurrent ? scheme.primary : scheme.onSurface,
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        Text(
          verse != null
              ? '${song.artist} • « $verse »'
              : withAlbum
              ? '${song.artist} • ${song.album}'
              : song.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          semanticsLabel: verse == null
              ? null
              : '${song.artist}, paroles : « $verse »',
          style: textTheme.bodySmall?.copyWith(
            fontSize: 13,
            height: 1.3,
            color: verse != null ? scheme.primary : scheme.onSurfaceVariant,
            fontStyle: verse != null ? FontStyle.italic : null,
          ),
        ),
      ],
    );
  }
}
