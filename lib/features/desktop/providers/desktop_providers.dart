/// PC : ce que la fenêtre montre, et le volume de Musync.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the panel on the right shows.
enum SidePanel { lyrics, queue }

/// The open side panel, or null when it is closed. The lyrics are what
/// Musync is for: they are there from the start.
final sidePanelProvider = StateProvider<SidePanel?>((ref) => SidePanel.lyrics);

/// Whether the large now-playing view covers the library.
final nowPlayingOpenProvider = StateProvider<bool>((ref) => false);

/// Whether the lyrics cover the whole window — and, on Windows, the whole
/// screen: for the karaoke when it is on, to sing with the voice otherwise.
final fullScreenProvider = NotifierProvider<FullScreenNotifier, bool>(
  FullScreenNotifier.new,
);

class FullScreenNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() => _set(!state);

  void leave() {
    if (state) _set(false);
  }

  void _set(bool fullScreen) {
    state = fullScreen;
    unawaited(ref.read(desktopWindowProvider).setFullScreen(fullScreen));
  }
}

/// The screen open in the central area (an [AppRoutes] name).
final contentRouteProvider = StateProvider<String>((ref) => AppRoutes.library);

/// What the player bar and the shortcuts ask of the library screen.
enum LibraryCommand { search, locateCurrent }

/// The last command, numbered so that asking twice is heard twice.
final libraryCommandProvider =
    StateProvider<({LibraryCommand command, int number})?>((ref) => null);

void sendLibraryCommand(WidgetRef ref, LibraryCommand command) {
  final commands = ref.read(libraryCommandProvider.notifier);
  commands.state = (
    command: command,
    number: (commands.state?.number ?? 0) + 1,
  );
}

/// Musync's own volume, 0 to 1, kept from one launch to the next.
final desktopVolumeProvider = NotifierProvider<DesktopVolumeNotifier, double>(
  DesktopVolumeNotifier.new,
);

class DesktopVolumeNotifier extends Notifier<double> {
  static const String prefsKey = 'desktop_volume';

  /// What « unmute » comes back to.
  double _beforeMute = 1;

  @override
  double build() {
    unawaited(_restore());
    return 1;
  }

  Future<void> _restore() async {
    final saved = (await SharedPreferences.getInstance()).getDouble(prefsKey);
    if (saved != null) await _apply(saved);
  }

  /// Follows the slider; [save] once it is released.
  Future<void> set(double volume, {bool save = true}) async {
    await _apply(volume);
    if (!save) return;
    await (await SharedPreferences.getInstance()).setDouble(prefsKey, state);
  }

  Future<void> toggleMute() {
    if (state == 0) return set(_beforeMute == 0 ? 1 : _beforeMute);
    _beforeMute = state;
    return set(0);
  }

  Future<void> _apply(double volume) async {
    state = volume.clamp(0.0, 1.0);
    try {
      // The ear is not linear: half-way along the slider has to sound like
      // half as loud, which is an eighth of the gain.
      final gain = state * state * state;
      await ref.read(audioPlayerServiceProvider).setUserVolume(gain);
    } on Exception catch (error) {
      DebugLog.instance.warning('Audio', 'Volume non réglé', error: error);
    }
  }
}
