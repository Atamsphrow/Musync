/// PC : sous les paroles, tant que « Sans la voix » est demandé — où en est la
/// voix, la tonalité, et l'instrumental à garder.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/karaoke/ui/karaoke_strip.dart';
import 'package:musync/features/karaoke/ui/key_control.dart';
import 'package:musync/features/karaoke/ui/voice_button.dart';
import 'package:musync/features/player/providers/player_provider.dart';

class VoiceStrip extends ConsumerWidget {
  const VoiceStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:isOn, :isVoiceGone, :isDone) = ref.watch(
      karaokeProvider.select(
        (it) => (isOn: it.isOn, isVoiceGone: it.isVoiceGone, isDone: it.isDone),
      ),
    );
    if (!isOn) return const SizedBox.shrink();
    final song = ref.watch(currentSongProvider);
    final text = isVoiceGone
        ? 'Sans la voix'
        : ref.watch(voiceStatusProvider.select((status) => status.text));
    return KaraokeStrip(
      child: Row(
        children: [
          Expanded(child: KaraokeStripText(text)),
          const KeyControl(),
          IconButton(
            iconSize: 20,
            icon: const Icon(Icons.save_alt),
            tooltip: 'Enregistrer l’instrumental',
            onPressed: isDone && song != null
                ? () => unawaited(saveInstrumental(context, ref, song))
                : null,
          ),
        ],
      ),
    );
  }
}
