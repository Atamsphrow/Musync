/// PC : l'icône près de l'horloge. Fermer la fenêtre la réduit là, et la
/// musique continue.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/desktop/providers/player_commands.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether closing the window leaves Musync near the clock. Null until the
/// setting is read: an icon that is not wanted must not even flash.
final closeToTrayProvider = NotifierProvider<CloseToTrayNotifier, bool?>(
  CloseToTrayNotifier.new,
);

class CloseToTrayNotifier extends Notifier<bool?> {
  static const String prefsKey = 'desktop_close_to_tray';
  static const bool byDefault = true;

  @override
  bool? build() {
    unawaited(_restore());
    return null;
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    // Not over a choice made meanwhile.
    state ??= prefs.getBool(prefsKey) ?? byDefault;
  }

  Future<void> set(bool closeToTray) async {
    state = closeToTray;
    await (await SharedPreferences.getInstance()).setBool(
      prefsKey,
      closeToTray,
    );
  }
}

/// Keeps the icon in step with what plays, and carries out its menu.
final trayProvider = Provider<void>((ref) {
  final window = ref.watch(desktopWindowProvider);
  if (!window.isAvailable) return;

  final events = window.events.listen((event) {
    if (event.name == 'hidden') {
      ref.read(fullScreenProvider.notifier).leave();
    } else if (event.name == 'trayAction') {
      if (event.value == 'lyrics') {
        unawaited(ref.read(floatingLyricsProvider.notifier).toggle());
      } else {
        runPlayerCommand(ref, event.value);
      }
    }
  });
  ref.onDispose(() => unawaited(events.cancel()));

  // Once everything has changed, and once for it all. Read from inside a
  // change, a provider that is itself being refreshed is rebuilt twice, and
  // Riverpod throws: the whole window gave way to an error screen.
  var scheduled = false;
  var disposed = false;
  ref.onDispose(() => disposed = true);

  void show() {
    scheduled = false;
    if (disposed) return;
    final enabled = ref.read(closeToTrayProvider);
    if (enabled == null) return;
    final song = ref.read(currentSongProvider);
    unawaited(
      window.setTray(
        enabled: enabled,
        tooltip: song == null ? 'Musync' : '${song.title} – ${song.artist}',
        playing: ref.read(isPlayingProvider),
        lyricsShown: ref.read(floatingLyricsProvider),
      ),
    );
  }

  void update() {
    if (scheduled) return;
    scheduled = true;
    scheduleMicrotask(show);
  }

  ref
    ..listen(closeToTrayProvider, (_, _) => update(), fireImmediately: true)
    ..listen(currentSongProvider, (_, _) => update())
    ..listen(isPlayingProvider, (_, _) => update())
    ..listen(floatingLyricsProvider, (_, _) => update());
});
