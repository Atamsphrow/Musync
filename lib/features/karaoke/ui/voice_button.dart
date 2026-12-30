/// PC : le bouton « Karaoké », et où en est le morceau.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/ui/two_state_button.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/karaoke/ui/karaoke_texts.dart';
import 'package:musync/features/player/providers/player_provider.dart';

/// What becomes of the voice, in words.
///
/// [isBusy] until it is gone; [share] of the work is done, from 0 to 1, once
/// that is known.
typedef VoiceStatus = ({String text, bool isBusy, double? share});

final voiceStatusProvider = Provider<VoiceStatus>((ref) {
  final karaoke = ref.watch(karaokeProvider);
  final model = ref.watch(
    karaokeModelsProvider.select((it) => it.valueOrNull?[KaraokeModel.voice]),
  );
  final isPlaying = ref.watch(currentSongProvider.select((it) => it != null));
  VoiceStatus idle(String text) => (text: text, isBusy: false, share: null);
  if (!karaoke.isOn) return idle('Karaoké (K)');
  if (model case ModelDownloading(:final received, :final isCut)) {
    final share = received / KaraokeModel.voice.size;
    return (
      text:
          'Téléchargement : ${percentOf(share)}'
          '${isCut ? ', connexion coupée' : ''}',
      isBusy: true,
      share: received == 0 ? null : share,
    );
  }
  if (karaoke.isVoiceGone) return idle('Arrêter le karaoké (K)');
  if (karaoke.failure case final failure?) return idle(failure);
  if (!isPlaying) {
    return idle('Karaoké activé : les morceaux seront joués sans la voix');
  }
  return (text: _delayIn(karaoke), isBusy: true, share: karaoke.progress);
});

/// How long until the voice goes, or goes again.
String _delayIn(KaraokeState karaoke) => switch (karaoke) {
  KaraokeState(isVoiceBack: true, wait: null) =>
    'La voix revient jusqu’à la fin du morceau',
  KaraokeState(isVoiceBack: true, :final wait?) =>
    'La voix revient, et repart dans ${delayOf(wait)}',
  KaraokeState(:final wait?) => 'La voix part dans ${delayOf(wait)}',
  _ => 'La voix va partir',
};

class VoiceButton extends ConsumerWidget {
  const VoiceButton({super.key, this.iconSize = 20});

  final double iconSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isOn = ref.watch(karaokeProvider.select((it) => it.isOn));
    final hasFailed = ref.watch(
      karaokeProvider.select((it) => it.isOn && it.failure != null),
    );
    final (:text, :isBusy, :share) = ref.watch(voiceStatusProvider);
    final color = hasFailed ? scheme.error : scheme.primary;
    return Stack(
      alignment: Alignment.center,
      children: [
        TwoStateButton(
          isOn: isOn,
          color: color,
          iconSize: iconSize,
          icon: Icons.mic_external_on_outlined,
          iconOn: Icons.mic_external_on,
          tooltip: text,
          onPressed: () => unawaited(toggleVoice(context, ref)),
        ),
        if (isBusy)
          IgnorePointer(
            child: SizedBox.square(
              dimension: iconSize + 18,
              child: CircularProgressIndicator(value: share, strokeWidth: 2),
            ),
          ),
      ],
    );
  }
}

/// What the full screen is for: the karaoke, or to sing along with the voice.
final singingModeProvider = Provider<String>(
  (ref) =>
      ref.watch(karaokeProvider.select((it) => it.isOn)) ? 'Karaoké' : 'Sing',
);

/// What is under way, for the full screen, where nothing else tells: the
/// karaoke, how long before the voice goes, or the song as it is.
class SingingMode extends ConsumerWidget {
  const SingingMode({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:text, :isBusy, share: _) = ref.watch(voiceStatusProvider);
    final staysWithVoice = ref.watch(
      karaokeProvider.select((it) => !it.isOn || it.failure != null),
    );
    return Text(
      isBusy
          ? text
          : staysWithVoice
          ? 'Sing (avec la voix)'
          : 'Karaoké',
      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
