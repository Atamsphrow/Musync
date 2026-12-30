/// PC : dans la file d'attente, de quoi la préparer d'avance pour le karaoké,
/// et où elle en est.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/karaoke/ui/karaoke_strip.dart';
import 'package:musync/features/player/providers/player_provider.dart';

class PrepareQueueButton extends ConsumerWidget {
  const PrepareQueueButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPlaying = ref.watch(currentSongProvider.select((it) => it != null));
    return IconButton(
      iconSize: 20,
      icon: const Icon(Icons.mic_external_on_outlined),
      tooltip: 'Préparer la file pour le karaoké',
      onPressed: isPlaying ? () => unawaited(prepareQueue(context, ref)) : null,
    );
  }
}

/// Nothing at all when nothing is made ready ahead of time.
class QueuePreparationStrip extends ConsumerWidget {
  const QueuePreparationStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (preparation, isOn) = ref.watch(
      karaokeProvider.select((it) => (it.preparation, it.isOn)),
    );
    if (preparation == null) return const SizedBox.shrink();
    final (:ready, :failed, :total, :share, :isWhole) = preparation;
    final isOver = ready + failed == total;
    final songs = '$ready ${ready > 1 ? 'morceaux prêts' : 'morceau prêt'}';
    final text =
        'Karaoké : $songs'
        '${isOver ? '' : ' sur $total'}'
        '${failed == 0 ? '' : ', $failed en échec (voir le Journal)'}'
        '${isWhole
            ? ''
            : isOn
            ? '. La suite se prépare pendant l’écoute.'
            : ', deux heures de musique au plus'}';
    return KaraokeStrip(
      child: Row(
        children: [
          Expanded(
            child: isOver
                ? KaraokeStripText(text)
                : KaraokeStripProgress(text, share: share),
          ),
          // With « Karaoké » on, there may be more to do later.
          if (!isOver || !isOn) ...[
            const SizedBox(width: 4),
            IconButton(
              iconSize: 20,
              icon: const Icon(Icons.close),
              tooltip: isOver ? 'Fermer' : 'Arrêter',
              onPressed: ref.read(karaokeProvider.notifier).stopPreparing,
            ),
          ],
        ],
      ),
    );
  }
}
