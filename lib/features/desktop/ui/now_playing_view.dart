/// PC : la grande vue du morceau en cours — la pochette à gauche, les
/// paroles en très grand à droite.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/ui/floating_lyrics_button.dart';
import 'package:musync/features/desktop/ui/side_panel.dart';
import 'package:musync/features/karaoke/ui/voice_button.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/player_screen.dart';

/// Size of the line being sung for a view [width] wide, before the user's
/// own « Taille du texte ».
double largeLyricsSize(double width) => (width * 0.026).clamp(28.0, 44.0);

class NowPlayingView extends ConsumerWidget {
  const NowPlayingView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final song = ref.watch(currentSongProvider);
    final panel = ref.watch(sidePanelProvider) ?? SidePanel.lyrics;
    // A Scaffold, so that messages show over this view too.
    return Scaffold(
      backgroundColor: scheme.surface,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(
                scheme.primaryContainer.withValues(alpha: 0.55),
                scheme.surface,
              ),
              scheme.surface,
            ],
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            children: [
              Positioned.fill(
                child: Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: _Cover(song: song, height: constraints.maxHeight),
                    ),
                    Expanded(
                      flex: 3,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 32),
                        child: PlayingPanelBody(
                          panel: panel,
                          fontSize: largeLyricsSize(constraints.maxWidth),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                right: 16,
                top: 16,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const FloatingLyricsButton(iconSize: 24),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.fullscreen),
                      tooltip:
                          '${ref.watch(singingModeProvider)} '
                          'en plein écran (F11)',
                      onPressed: ref.read(fullScreenProvider.notifier).toggle,
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 16,
                top: 16,
                child: IconButton(
                  icon: const Icon(Icons.keyboard_arrow_down),
                  tooltip: 'Revenir à la bibliothèque (Échap)',
                  onPressed: () =>
                      ref.read(nowPlayingOpenProvider.notifier).state = false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.song, required this.height});

  static const double _maxSize = 460;

  /// What the title, the artist, the album and the margins need under it.
  static const double _textRoom = 220;

  final Song? song;
  final double height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            // The pane brings its own 32 px on each side.
            height: max(120, min(_maxSize, height - _textRoom)),
            child: ArtworkPane(song: song),
          ),
          const SizedBox(height: 24),
          if (song case final song?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                children: [
                  Text(
                    song.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (song.album.isNotEmpty)
                    Text(
                      song.album,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
