/// PC : les raccourcis clavier.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/desktop/providers/media_controls_provider.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/library/providers/library_selection_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';

/// Listens to every key nothing inside [child] has used.
///
/// Ctrl combinations and the multimedia keys work everywhere. The bare keys —
/// Space, the arrows, M, V — only where the library or the large view shows,
/// and never while typing: an editor has its own use for them.
class DesktopShortcuts extends ConsumerWidget {
  const DesktopShortcuts({
    super.key,
    required this.routes,
    required this.onTogglePanel,
    required this.child,
  });

  final ContentRoutes routes;
  final void Function(SidePanel panel) onTogglePanel;
  final Widget child;

  static const Duration _seekStep = Duration(seconds: 5);
  static const double _volumeStep = 0.05;

  static bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null &&
        (context.widget is EditableText ||
            context.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  @override
  // A scope, not a plain Focus: when what holds the focus goes away — a panel
  // closed, the library covered — it falls back here, and the keys still work.
  Widget build(BuildContext context, WidgetRef ref) => FocusScope(
    autofocus: true,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      final action = _actionFor(context, ref, event);
      if (action == null) return KeyEventResult.ignored;
      action();
      return KeyEventResult.handled;
    },
    child: child,
  );

  VoidCallback? _actionFor(
    BuildContext context,
    WidgetRef ref,
    KeyEvent event,
  ) {
    final key = event.logicalKey;
    final player = ref.read(audioPlayerServiceProvider);
    void run(Future<void> Function() action) =>
        unawaited(PlayerControls.run(action));
    void playPause() => run(player.isPlaying ? player.pause : player.play);

    // A key held down seeks or turns the volume, but skips one track.
    final first = event is KeyDownEvent;
    // Windows hands the multimedia keys over by itself when it can (see
    // mediaControlsProvider): used here too, each press would count twice.
    if (first && !ref.read(mediaControlsProvider)) {
      if (key == LogicalKeyboardKey.mediaPlayPause) return playPause;
      if (key == LogicalKeyboardKey.mediaTrackNext) {
        return () => run(player.next);
      }
      if (key == LogicalKeyboardKey.mediaTrackPrevious) {
        return () => run(player.previous);
      }
    }
    if (first) {
      if (key == LogicalKeyboardKey.escape) return _escape(ref);
      if (key == LogicalKeyboardKey.f11) {
        return ref.read(fullScreenProvider.notifier).toggle;
      }
    }

    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed) {
      if (first && key == LogicalKeyboardKey.keyF) {
        return () async {
          if (await showLibrary(ref)) {
            sendLibraryCommand(ref, LibraryCommand.search);
          }
        };
      }
      if (first && key == LogicalKeyboardKey.keyL) {
        if (keys.isShiftPressed) {
          return () =>
              unawaited(ref.read(floatingLyricsProvider.notifier).toggle());
        }
        // Full screen, there is nothing but lyrics already.
        if (ref.read(fullScreenProvider)) return null;
        return () => onTogglePanel(SidePanel.lyrics);
      }
      if (_typing) return null;
      if (first && key == LogicalKeyboardKey.arrowRight) {
        return () => run(player.next);
      }
      if (first && key == LogicalKeyboardKey.arrowLeft) {
        return () => run(player.previous);
      }
      if (key == LogicalKeyboardKey.arrowUp) return _volume(ref, _volumeStep);
      if (key == LogicalKeyboardKey.arrowDown) {
        return _volume(ref, -_volumeStep);
      }
      return null;
    }

    if (keys.isAltPressed || keys.isMetaPressed || _typing) return null;
    if (!routes.atLibrary &&
        !ref.read(nowPlayingOpenProvider) &&
        !ref.read(fullScreenProvider)) {
      return null;
    }
    if (first && key == LogicalKeyboardKey.space) return playPause;
    if (key == LogicalKeyboardKey.arrowRight) {
      return () => run(() => player.seekBy(_seekStep));
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      return () => run(() => player.seekBy(-_seekStep));
    }
    if (first && key == LogicalKeyboardKey.keyM) {
      return () =>
          unawaited(ref.read(desktopVolumeProvider.notifier).toggleMute());
    }
    if (first && key == LogicalKeyboardKey.keyV) {
      return () => unawaited(toggleVoice(context, ref));
    }
    return null;
  }

  VoidCallback _volume(WidgetRef ref, double step) =>
      () => unawaited(
        ref
            .read(desktopVolumeProvider.notifier)
            .set(ref.read(desktopVolumeProvider) + step),
      );

  /// Backs out of one thing at a time: the field, the full screen, the large
  /// view, the open screen, the selection. Null when there is nothing to leave.
  VoidCallback? _escape(WidgetRef ref) {
    if (_typing) return () => FocusManager.instance.primaryFocus?.unfocus();
    if (ref.read(fullScreenProvider)) {
      return ref.read(fullScreenProvider.notifier).leave;
    }
    if (ref.read(nowPlayingOpenProvider)) {
      return () => ref.read(nowPlayingOpenProvider.notifier).state = false;
    }
    final navigator = contentNavigatorKey.currentState;
    if (navigator != null && navigator.canPop()) {
      return () => unawaited(navigator.maybePop());
    }
    if (ref.read(librarySelectionProvider).isNotEmpty) {
      return ref.read(librarySelectionProvider.notifier).clear;
    }
    return null;
  }
}
