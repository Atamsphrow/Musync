/// PC : la barre de lecture, en bas, sur toute la largeur — le morceau, les
/// commandes, puis les paroles, la file et le volume.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/desktop/providers/tray_provider.dart';
import 'package:musync/features/desktop/ui/action_menu.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/desktop/ui/framed_cover.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/karaoke/ui/voice_button.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/favorites_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/providers/sleep_timer_provider.dart';
import 'package:musync/features/player/ui/player_screen.dart';
import 'package:musync/features/player/ui/queues_sheet.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';
import 'package:musync/features/player/ui/widgets/sleep_timer_button.dart';

class DesktopPlayerBar extends ConsumerWidget {
  const DesktopPlayerBar({
    super.key,
    required this.shownPanel,
    required this.onTogglePanel,
  });

  static const double height = 92;

  /// What the window really shows, beside the library or in the large view.
  final SidePanel? shownPanel;

  /// Shows [SidePanel] wherever the window has room for it, or hides it.
  final void Function(SidePanel panel) onTogglePanel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final song = ref.watch(currentSongProvider);
    return Material(
      color: scheme.surfaceContainer,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            Expanded(flex: 3, child: _Track(song: song)),
            Expanded(
              flex: 4,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const PlayerControls(compact: true),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: PlayerSeekBar(song: song, inline: true),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 3,
              child: _Tools(
                song: song,
                shownPanel: shownPanel,
                onTogglePanel: onTogglePanel,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The cover opens the large view, the heart keeps the track.
class _Track extends ConsumerWidget {
  const _Track({required this.song});

  final Song? song;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final song = this.song;
    if (song == null) return const SizedBox.shrink();
    final isFavorite = ref.watch(favoritesProvider).contains(song.filePath);
    final open = ref.watch(nowPlayingOpenProvider);
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Row(
        children: [
          Flexible(
            child: Tooltip(
              message: open ? 'Réduire la grande vue' : 'Afficher en grand',
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () =>
                    ref.read(nowPlayingOpenProvider.notifier).state = !open,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FramedThumbnail(songId: song.id, size: 56, radius: 8),
                      const SizedBox(width: 14),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              song.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleSmall?.copyWith(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              song.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            iconSize: 20,
            isSelected: isFavorite,
            icon: const Icon(Icons.favorite_border),
            selectedIcon: Icon(Icons.favorite, color: scheme.primary),
            tooltip: isFavorite ? 'Retirer des favoris' : 'Ajouter aux favoris',
            onPressed: () =>
                unawaited(ref.read(favoritesProvider.notifier).toggle(song)),
          ),
        ],
      ),
    );
  }
}

class _Tools extends ConsumerWidget {
  const _Tools({
    required this.song,
    required this.shownPanel,
    required this.onTogglePanel,
  });

  static const double _margin = 12;

  /// With less room than this the volume gives its slider up, not its button.
  static const double _minSlider = 76;

  final Song? song;
  final SidePanel? shownPanel;
  final void Function(SidePanel panel) onTogglePanel;

  void _openMenu(BuildContext context, WidgetRef ref) {
    final song = this.song;
    final box = context.findRenderObject()! as RenderBox;
    final floating = ref.read(floatingLyricsProvider.notifier);
    unawaited(
      showActionMenu(context, box.localToGlobal(Offset.zero), [
        if (song != null) ...[
          MenuAction(Icons.my_location, 'Retrouver dans la liste', () async {
            if (await showLibrary(ref)) {
              sendLibraryCommand(ref, LibraryCommand.locateCurrent);
            }
          }),
          null,
          ...songToolActions(ref, song),
          MenuAction(
            Icons.block,
            'Paroles incorrectes',
            () => unawaited(markLyricsMismatch(context, ref, song)),
          ),
          null,
        ],
        MenuAction(
          Icons.mic_external_on_outlined,
          ref.read(karaokeProvider).isOn ? 'Arrêter le karaoké' : 'Karaoké',
          () => unawaited(toggleVoice(context, ref)),
        ),
        MenuAction(
          Icons.fullscreen,
          '${ref.read(singingModeProvider)} en plein écran',
          ref.read(fullScreenProvider.notifier).toggle,
        ),
        if (floating.isAvailable)
          MenuAction(
            Icons.picture_in_picture_alt,
            ref.read(floatingLyricsProvider)
                ? 'Fermer les paroles flottantes'
                : 'Paroles flottantes',
            () => unawaited(floating.toggle()),
          ),
        null,
        MenuAction(
          Icons.timer_outlined,
          'Minuteur d’arrêt',
          () => showSleepTimerSheet(context),
        ),
        MenuAction(
          Icons.playlist_play,
          'Files d’attente enregistrées',
          () => unawaited(showQueuesSheet(context)),
        ),
        // Closing the window is not enough then.
        if (floating.isAvailable &&
            (ref.read(closeToTrayProvider) ?? false)) ...[
          null,
          MenuAction(
            Icons.power_settings_new,
            'Quitter Musync',
            () => unawaited(ref.read(desktopWindowProvider).quit()),
          ),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timerActive = ref.watch(sleepTimerProvider.select((t) => t.active));
    final scheme = Theme.of(context).colorScheme;

    Widget toggle(SidePanel value, IconData icon, String tooltip) => IconButton(
      iconSize: 20,
      isSelected: shownPanel == value,
      style: shownPanel == value
          ? IconButton.styleFrom(
              backgroundColor: scheme.primary.withValues(alpha: 0.16),
              foregroundColor: scheme.primary,
            )
          : null,
      icon: Icon(icon),
      tooltip: tooltip,
      onPressed: () => onTogglePanel(value),
    );

    // Smaller with a mouse than with a finger.
    final button = 48 + Theme.of(context).visualDensity.baseSizeAdjustment.dx;

    return LayoutBuilder(
      builder: (context, constraints) {
        final room =
            constraints.maxWidth - _margin - button * (timerActive ? 5 : 4);
        return Padding(
          padding: const EdgeInsets.only(right: _margin),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (timerActive) const SleepTimerButton(),
              // The menu has it too.
              if (room >= button) const VoiceButton(),
              toggle(
                SidePanel.lyrics,
                Icons.lyrics_outlined,
                'Paroles (Ctrl+L)',
              ),
              toggle(SidePanel.queue, Icons.queue_music, 'File d’attente'),
              Flexible(child: _Volume(withSlider: room - button >= _minSlider)),
              Builder(
                builder: (context) => IconButton(
                  iconSize: 20,
                  icon: const Icon(Icons.more_horiz),
                  tooltip: 'Plus d’actions',
                  onPressed: () => _openMenu(context, ref),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The volume follows the slider, and the mouse wheel over it.
class _Volume extends ConsumerWidget {
  const _Volume({required this.withSlider});

  final bool withSlider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volume = ref.watch(desktopVolumeProvider);
    final notifier = ref.read(desktopVolumeProvider.notifier);
    return Listener(
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent) return;
        unawaited(
          notifier.set(volume + (event.scrollDelta.dy < 0 ? 0.05 : -0.05)),
        );
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            iconSize: 20,
            icon: Icon(
              volume == 0
                  ? Icons.volume_off
                  : volume < 0.5
                  ? Icons.volume_down
                  : Icons.volume_up,
            ),
            tooltip: volume == 0 ? 'Remettre le son (M)' : 'Couper le son (M)',
            onPressed: () => unawaited(notifier.toggleMute()),
          ),
          if (withSlider)
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Semantics(
                  label: 'Volume',
                  child: Slider(
                    value: volume,
                    onChanged: (value) =>
                        unawaited(notifier.set(value, save: false)),
                    onChangeEnd: (value) => unawaited(notifier.set(value)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
