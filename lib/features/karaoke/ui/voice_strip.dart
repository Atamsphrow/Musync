/// PC : sous les paroles, tant que « Sans la voix » est demandé — où en est la
/// voix, et la tonalité.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_strip.dart';
import 'package:musync/features/karaoke/ui/key_control.dart';
import 'package:musync/features/karaoke/ui/voice_button.dart';

class VoiceStrip extends ConsumerWidget {
  const VoiceStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:isOn, :isVoiceGone) = ref.watch(
      karaokeProvider.select(
        (it) => (isOn: it.isOn, isVoiceGone: it.isVoiceGone),
      ),
    );
    if (!isOn) return const SizedBox.shrink();
    final text = isVoiceGone
        ? 'Sans la voix'
        : ref.watch(voiceStatusProvider.select((status) => status.text));
    return KaraokeStrip(
      child: Row(
        children: [
          Expanded(child: KaraokeStripText(text)),
          const KeyControl(),
        ],
      ),
    );
  }
}
