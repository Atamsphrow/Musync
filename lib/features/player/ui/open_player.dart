/// Lancer un morceau depuis une liste, et l'afficher là où il se montre :
/// l'écran de lecture sur le téléphone, la fenêtre elle-même sur PC.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';

/// Plays [args] and shows it. On a PC the list stays where it is: the lyrics
/// beside it and the bar below already follow the track.
Future<void> openPlayer(
  BuildContext context,
  WidgetRef ref,
  SongRouteArgs args,
) async {
  if (!isDesktop) {
    await Navigator.pushNamed(context, AppRoutes.player, arguments: args);
    return;
  }
  if (ref.read(currentSongProvider) == args.song) {
    // Clicking the paused track means « go on ».
    final service = ref.read(audioPlayerServiceProvider);
    if (!service.isPlaying) unawaited(PlayerControls.run(service.play));
    return;
  }
  startSong(context, ref, args);
}

/// Starts [args], unless its song is already the current one.
void startSong(BuildContext context, WidgetRef ref, SongRouteArgs args) {
  if (ref.read(currentSongProvider) == args.song) return;
  // A list started from here is kept among the queues, under its name.
  final queue = args.queue;
  if (queue != null && queue.isNotEmpty) {
    unawaited(
      ref
          .read(namedQueuesProvider.notifier)
          .remember(args.queueName ?? 'Lecture', queue, index: args.index ?? 0),
    );
  }
  final messenger = ScaffoldMessenger.maybeOf(context);
  // Fire-and-forget, but a corrupt or missing file must not fail
  // silently: surface it instead of opening a mute player.
  unawaited(
    ref
        .read(audioPlayerServiceProvider)
        .playSong(args.song, queue: args.queue, index: args.index)
        .catchError((Object _) {
          if (messenger == null || !messenger.mounted) return;
          // Says whether the file is gone or only unreadable: « corrupt »
          // was the only message, even for a track deleted since the last
          // scan — which a refresh fixes and a re-encode does not.
          messenger.showOnly(
            SnackBar(
              content: Text(
                PlaybackFailure.of(args.song, canSkip: false).message,
              ),
            ),
          );
        }),
  );
}

/// Opens a song's screen (search, timing, tags). On a PC the lyrics sit
/// outside the content area: the screen opens in that area, not over them.
Future<void> openSongScreen(
  BuildContext context,
  WidgetRef ref,
  String route,
  SongRouteArgs args,
) async {
  if (!isDesktop) {
    await Navigator.pushNamed(context, route, arguments: args);
    return;
  }
  await openContentRoute(ref, route, args: args);
}
