/// PC : les commandes de lecture que Windows envoie par leur nom — touches
/// multimédias, paroles flottantes, icône près de l'horloge.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';

/// Runs the command called [name]; anything else is ignored.
void runPlayerCommand(Ref ref, Object? name) {
  final player = ref.read(audioPlayerServiceProvider);
  final action = switch (name) {
    'play' => player.play,
    'pause' => player.pause,
    'playPause' => player.isPlaying ? player.pause : player.play,
    'next' => player.next,
    'previous' => player.previous,
    _ => null,
  };
  if (action != null) unawaited(PlayerControls.run(action));
}
