/// PC : à droite de la bibliothèque, les paroles en grand — ou la file
/// d'attente.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/karaoke/ui/lyrics_strip.dart';
import 'package:musync/features/karaoke/ui/queue_preparation.dart';
import 'package:musync/features/karaoke/ui/voice_strip.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/player_screen.dart';
import 'package:musync/features/player/ui/queue_screen.dart';

class DesktopSidePanel extends ConsumerWidget {
  const DesktopSidePanel({super.key, required this.panel});

  final SidePanel panel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final title = textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600);
    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        children: [
          SizedBox(
            height: 64,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: switch (panel) {
                      SidePanel.lyrics => Text('Paroles', style: title),
                      SidePanel.queue => QueueSummaryTitle(style: title),
                    },
                  ),
                  if (panel == SidePanel.queue) const PrepareQueueButton(),
                  if (panel == SidePanel.lyrics) ...[
                    const _FloatingLyricsButton(),
                    IconButton(
                      iconSize: 20,
                      icon: const Icon(Icons.open_in_full),
                      tooltip: 'Agrandir les paroles',
                      onPressed: () =>
                          ref.read(nowPlayingOpenProvider.notifier).state =
                              true,
                    ),
                  ],
                  IconButton(
                    iconSize: 20,
                    icon: const Icon(Icons.close),
                    tooltip: 'Fermer le panneau',
                    onPressed: () =>
                        ref.read(sidePanelProvider.notifier).state = null,
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: PlayingPanelBody(panel: panel, fontSize: 24)),
        ],
      ),
    );
  }
}

/// Shows or closes the floating lyrics. Absent where they cannot exist.
class _FloatingLyricsButton extends ConsumerWidget {
  const _FloatingLyricsButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(floatingLyricsProvider);
    final notifier = ref.read(floatingLyricsProvider.notifier);
    if (!notifier.isAvailable) return const SizedBox.shrink();
    return IconButton(
      iconSize: 20,
      isSelected: shown,
      icon: const Icon(Icons.picture_in_picture_alt),
      tooltip: shown
          ? 'Fermer les paroles flottantes (Ctrl+Maj+L)'
          : 'Paroles flottantes (Ctrl+Maj+L)',
      onPressed: () => unawaited(notifier.toggle()),
    );
  }
}

/// The lyrics or the queue, for the side panel and the large view.
class PlayingPanelBody extends ConsumerWidget {
  const PlayingPanelBody({
    super.key,
    required this.panel,
    required this.fontSize,
    this.withStrip = true,
  });

  final SidePanel panel;
  final double fontSize;

  /// Whether [LyricsStrip] and [VoiceStrip] go under the lyrics.
  final bool withStrip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (panel == SidePanel.queue) {
      return const Column(
        children: [
          Expanded(child: QueueListBody()),
          QueuePreparationStrip(),
        ],
      );
    }
    final song = ref.watch(currentSongProvider);
    if (song == null) return const _NothingPlaying();
    final lyrics = LyricsPane(song: song, fontSize: fontSize);
    if (!withStrip) return lyrics;
    return Column(
      children: [
        Expanded(child: lyrics),
        const LyricsStrip(),
        const VoiceStrip(),
      ],
    );
  }
}

class _NothingPlaying extends StatelessWidget {
  const _NothingPlaying();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 48,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16),
            Text(
              'Lancez un morceau : ses paroles s’affichent ici.',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
