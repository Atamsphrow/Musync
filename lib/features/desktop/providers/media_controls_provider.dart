/// PC : le morceau dans le volet multimédia de Windows, et les touches
/// multimédias du clavier, même quand une autre fenêtre est devant.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';

/// True once Windows hands the multimedia keys to Musync. The window's own
/// shortcuts then leave them alone, or each press would count twice.
final mediaControlsProvider = NotifierProvider<MediaControlsNotifier, bool>(
  MediaControlsNotifier.new,
);

class MediaControlsNotifier extends Notifier<bool> {
  late DesktopWindow _window;

  @override
  bool build() {
    _window = ref.watch(desktopWindowProvider);
    final events = _window.events.listen(_onEvent);
    ref.onDispose(() => unawaited(events.cancel()));
    unawaited(_start());
    return false;
  }

  Future<void> _start() async {
    if (!await _window.startMedia()) return;
    state = true;
    ref.listen(
      currentSongProvider,
      (_, song) => unawaited(_showSong(song)),
      fireImmediately: true,
    );
    ref.listen(
      isPlayingProvider,
      (_, playing) => unawaited(_window.setMediaPlaying(playing)),
      fireImmediately: true,
    );
  }

  Future<void> _showSong(Song? song) async {
    if (song == null) return;
    await _window.setMediaTrack(title: song.title, artist: song.artist);
    try {
      final cover = await ref.read(musicScannerProvider).getArtwork(song.id);
      // Another track may have started while this cover was read.
      if (ref.read(currentSongProvider)?.id != song.id) return;
      await _window.setMediaCover(cover);
    } on Exception catch (error) {
      DebugLog.instance.warning(
        'Fenêtre',
        'Pochette illisible pour le volet multimédia',
        error: error,
      );
      await _window.setMediaCover(null);
    }
  }

  void _onEvent(DesktopWindowEvent event) {
    if (event.name != 'mediaButton') return;
    final player = ref.read(audioPlayerServiceProvider);
    final action = switch (event.value) {
      'play' => player.play,
      'pause' => player.pause,
      'next' => player.next,
      'previous' => player.previous,
      _ => null,
    };
    if (action != null) unawaited(PlayerControls.run(action));
  }
}
