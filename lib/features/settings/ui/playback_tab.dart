/// Settings › Lecture : le fondu, et les paroles hors du lecteur (« Paroles
/// partout », « Veille paroles »).
library;

import 'dart:async' show unawaited;

import 'package:musync/core/platform/desktop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/bubble/providers/bubble_provider.dart';
import 'package:musync/features/bubble/providers/lyrics_everywhere.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/features/desktop/providers/tray_provider.dart';
import 'package:musync/features/desktop/ui/keys_list.dart';
import 'package:musync/features/karaoke/ui/karaoke_settings.dart';
import 'package:musync/features/settings/data/playback_settings.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';

class PlaybackTab extends StatelessWidget {
  const PlaybackTab({super.key});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
    children: [
      const _TrackFadeSetting(),
      if (isDesktop) ...const [
        _CloseToTraySetting(),
        KaraokeSettings(),
        KeysList(),
      ] else ...const [_NotificationLineSetting(), _LockLyricsSettings()],
    ],
  );
}

/// « Fondu entre morceaux » : de 0 (désactivé) à 12 s.
class _TrackFadeSetting extends ConsumerWidget {
  const _TrackFadeSetting();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seconds = ref.watch(
      playbackSettingsProvider.select((s) => s.trackFadeSeconds),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: const Icon(Icons.graphic_eq),
            title: const Text('Fondu entre morceaux'),
            subtitle: Text(
              seconds == 0
                  ? 'Désactivé — les morceaux s’enchaînent sans blanc'
                  : 'La fin descend et le suivant monte sur $seconds s',
            ),
          ),
          Slider(
            value: seconds.toDouble(),
            max: PlaybackSettings.maxTrackFadeSeconds.toDouble(),
            divisions: PlaybackSettings.maxTrackFadeSeconds,
            label: seconds == 0 ? 'Désactivé' : '$seconds s',
            semanticFormatterCallback: (v) =>
                v == 0 ? 'Désactivé' : '${v.round()} secondes',
            onChanged: (v) => ref
                .read(playbackSettingsProvider.notifier)
                .setTrackFade(v.round()),
          ),
        ],
      ),
    );
  }
}

/// PC : ce que fait la croix de la fenêtre.
class _CloseToTraySetting extends ConsumerWidget {
  const _CloseToTraySetting();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(desktopWindowProvider).isAvailable) {
      return const SizedBox.shrink();
    }
    return SwitchListTile(
      secondary: const Icon(Icons.move_to_inbox_outlined),
      title: const Text('Continuer quand la fenêtre est fermée'),
      subtitle: const Text(
        'La croix réduit Musync près de l’horloge et la musique continue. '
        'Pour quitter : clic droit sur son icône.',
      ),
      value: ref.watch(closeToTrayProvider) ?? CloseToTrayNotifier.byDefault,
      onChanged: (on) =>
          unawaited(ref.read(closeToTrayProvider.notifier).set(on)),
    );
  }
}

/// « Paroles partout » : the same switch as the player's button, with what
/// it covers on this very phone.
class _NotificationLineSetting extends ConsumerStatefulWidget {
  const _NotificationLineSetting();

  @override
  ConsumerState<_NotificationLineSetting> createState() =>
      _NotificationLineSettingState();
}

class _NotificationLineSettingState
    extends ConsumerState<_NotificationLineSetting> {
  bool? _bubbleAllowed;

  @override
  void initState() {
    super.initState();
    unawaited(_probe());
  }

  Future<void> _probe() async {
    final bubble =
        await ref.read(lyricsBubbleProvider.notifier).permissionGranted();
    if (mounted) setState(() => _bubbleAllowed = bubble);
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(lyricsEverywhereActiveProvider);
    final covers = [
      'écran de verrouillage',
      if (_bubbleAllowed == true) 'bulle par-dessus les autres applis',
    ];
    final missing = [
      if (_bubbleAllowed == false)
        'bulle : autorisez « Afficher par-dessus les autres applications »',
    ];
    return SwitchListTile(
      secondary: const Icon(Icons.picture_in_picture_alt_outlined),
      title: const Text(kLyricsEverywhereName),
      subtitle: Text(
        'Le bouton du lecteur et de la notification. Sur ce téléphone : '
        '${covers.join(', ')}.'
        '${missing.isEmpty ? '' : ' Pas encore : ${missing.join(' ; ')}.'}'
        ' La ligne en cours remplace l’artiste dans la notification : les '
        'applis qui enregistrent vos écoutes (Last.fm…) pourraient la noter.',
      ),
      isThreeLine: true,
      value: active,
      onChanged: (on) async {
        if (on) {
          await startLyricsEverywhere(ref);
        } else {
          await stopLyricsEverywhere(ref);
        }
        await _probe();
      },
    );
  }
}

/// Les réglages de « Veille paroles » (lancée depuis le lecteur ou la
/// notification).
class _LockLyricsSettings extends ConsumerWidget {
  const _LockLyricsSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(playbackSettingsProvider);
    final notifier = ref.read(playbackSettingsProvider.notifier);
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Veille paroles', style: textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(
            'Lecteur › ⋯ Plus › Veille paroles, ou le bouton de la '
            'notification : les paroles en grand sur fond noir, par-dessus '
            'l’écran verrouillé. L’écran reste allumé tant qu’elle est '
            'ouverte.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Text('Luminosité du texte', style: textTheme.bodyMedium),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Faible')),
              ButtonSegment(value: 1, label: Text('Moyenne')),
              ButtonSegment(value: 2, label: Text('Normale')),
            ],
            selected: {settings.lockBrightness},
            showSelectedIcon: false,
            onSelectionChanged: (s) => notifier.update(
              settings.copyWith(lockBrightness: s.first),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Afficher la ligne suivante'),
            value: settings.lockShowNext,
            onChanged: (on) =>
                notifier.update(settings.copyWith(lockShowNext: on)),
          ),
          Text('Fermer après la pause', style: textTheme.bodyMedium),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: [
              for (final m in PlaybackSettings.lockPauseChoices)
                ButtonSegment(value: m, label: Text('$m min')),
            ],
            selected: {settings.lockCloseAfterPauseMinutes},
            showSelectedIcon: false,
            onSelectionChanged: (s) => notifier.update(
              settings.copyWith(lockCloseAfterPauseMinutes: s.first),
            ),
          ),
        ],
      ),
    );
  }
}
