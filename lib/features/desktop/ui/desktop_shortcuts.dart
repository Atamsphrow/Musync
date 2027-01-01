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
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';

/// The keys that work on every page, and what each does: for the settings,
/// which list them. Some do things no button does.
const List<(String, String)> desktopKeys = [
  ('Espace', 'Lecture ou pause'),
  ('N', 'Morceau suivant'),
  ('P', 'Morceau précédent'),
  ('← →', 'Reculer ou avancer de 5 s'),
  ('K', 'Karaoké'),
  ('F', 'Paroles flottantes'),
  ('F11', 'Plein écran'),
  ('R', 'Retrouver le morceau ou la ligne'),
  ('M', 'Couper le son'),
  ('Ctrl + ↑ ↓', 'Volume'),
  ('Ctrl + F', 'Rechercher'),
  ('Ctrl + L', 'Afficher ou cacher les paroles'),
  ('Échap', 'Revenir en arrière'),
];

/// Listens to every key nothing inside [child] has used.
///
/// Ctrl combinations and the multimedia keys always work, the bare keys on
/// every page but while typing.
class DesktopShortcuts extends ConsumerStatefulWidget {
  const DesktopShortcuts({
    super.key,
    required this.onTogglePanel,
    required this.child,
  });

  final void Function(SidePanel panel) onTogglePanel;
  final Widget child;

  @override
  ConsumerState<DesktopShortcuts> createState() => _DesktopShortcutsState();
}

class _DesktopShortcutsState extends ConsumerState<DesktopShortcuts> {
  static const Duration _seekStep = Duration(seconds: 5);
  static const double _volumeStep = 0.05;

  static bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null &&
        (context.widget is EditableText ||
            context.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKeyElsewhere);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKeyElsewhere);
    super.dispose();
  }

  /// Space over a menu, a sheet or a dialog: they open above this widget,
  /// whose scope hears nothing then. Only when it has no other use there, as
  /// on a field or a button chosen with the keyboard.
  bool _onKeyElsewhere(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.space ||
        (ModalRoute.of(context)?.isCurrent ?? true) ||
        FocusManager.instance.primaryFocus is! FocusScopeNode) {
      return false;
    }
    _playPause();
    return true;
  }

  void _run(Future<void> Function() action) =>
      unawaited(PlayerControls.run(action));

  void _playPause() {
    final player = ref.read(audioPlayerServiceProvider);
    _run(player.isPlaying ? player.pause : player.play);
  }

  Future<void> _tellLibrary(LibraryCommand command) async {
    if (await showLibrary(ref)) sendLibraryCommand(ref, command);
  }

  @override
  // A scope, not a plain Focus: when what holds the focus goes away — a panel
  // closed, the library covered — it falls back here, and the keys still work.
  Widget build(BuildContext context) => FocusScope(
    autofocus: true,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      final action = _actionFor(event);
      if (action == null) return KeyEventResult.ignored;
      action();
      return KeyEventResult.handled;
    },
    child: widget.child,
  );

  VoidCallback? _actionFor(KeyEvent event) {
    final key = event.logicalKey;
    final player = ref.read(audioPlayerServiceProvider);

    // A key held down seeks or turns the volume, but skips one track.
    final first = event is KeyDownEvent;
    // Windows hands the multimedia keys over by itself when it can (see
    // mediaControlsProvider): used here too, each press would count twice.
    if (first && !ref.read(mediaControlsProvider)) {
      if (key == LogicalKeyboardKey.mediaPlayPause) return _playPause;
      if (key == LogicalKeyboardKey.mediaTrackNext) {
        return () => _run(player.next);
      }
      if (key == LogicalKeyboardKey.mediaTrackPrevious) {
        return () => _run(player.previous);
      }
    }
    if (first) {
      if (key == LogicalKeyboardKey.escape) return _escape();
      if (key == LogicalKeyboardKey.f11) {
        return ref.read(fullScreenProvider.notifier).toggle;
      }
    }

    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed) {
      if (first && key == LogicalKeyboardKey.keyF) {
        return () => unawaited(_tellLibrary(LibraryCommand.search));
      }
      if (first && key == LogicalKeyboardKey.keyL) {
        if (keys.isShiftPressed) return _toggleFloatingLyrics;
        // Full screen, there is nothing but lyrics already.
        if (ref.read(fullScreenProvider)) return null;
        return () => widget.onTogglePanel(SidePanel.lyrics);
      }
      if (_typing) return null;
      if (first && key == LogicalKeyboardKey.arrowRight) {
        return () => _run(player.next);
      }
      if (first && key == LogicalKeyboardKey.arrowLeft) {
        return () => _run(player.previous);
      }
      if (key == LogicalKeyboardKey.arrowUp) return _volume(_volumeStep);
      if (key == LogicalKeyboardKey.arrowDown) return _volume(-_volumeStep);
      return null;
    }

    if (keys.isAltPressed || keys.isMetaPressed || _typing) return null;
    if (first) {
      if (_actionOfLetter(key) case final action?) return action;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      return () => _run(() => player.seekBy(_seekStep));
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      return () => _run(() => player.seekBy(-_seekStep));
    }
    return null;
  }

  /// What Space and the letters do, on whatever page.
  VoidCallback? _actionOfLetter(LogicalKeyboardKey key) {
    final player = ref.read(audioPlayerServiceProvider);
    if (key == LogicalKeyboardKey.space) return _playPause;
    if (key == LogicalKeyboardKey.keyN) return () => _run(player.next);
    if (key == LogicalKeyboardKey.keyP) return () => _run(player.previous);
    if (key == LogicalKeyboardKey.keyF) return _toggleFloatingLyrics;
    if (key == LogicalKeyboardKey.keyK) {
      return () => unawaited(toggleVoice(context, ref));
    }
    if (key == LogicalKeyboardKey.keyM) {
      return () =>
          unawaited(ref.read(desktopVolumeProvider.notifier).toggleMute());
    }
    if (key == LogicalKeyboardKey.keyR) {
      return _findCurrent;
    }
    return null;
  }

  /// Back to what is being played, in what is shown: the line being sung where
  /// the lyrics take all the room, the song in its list otherwise — and the
  /// line too, in the lyrics beside it.
  void _findCurrent() {
    ref.read(backToLineProvider.notifier).state++;
    if (!_areLyricsLarge) {
      unawaited(_tellLibrary(LibraryCommand.locateCurrent));
    }
  }

  /// Whether lyrics that follow the music are what the window shows.
  bool get _areLyricsLarge {
    final isLarge =
        ref.read(fullScreenProvider) ||
        ref.read(nowPlayingOpenProvider) &&
            ref.read(sidePanelProvider) != SidePanel.queue;
    final synced = ref.read(currentLyricsProvider).valueOrNull?.synced;
    return isLarge && (synced?.isNotEmpty ?? false);
  }

  void _toggleFloatingLyrics() =>
      unawaited(ref.read(floatingLyricsProvider.notifier).toggle());

  VoidCallback _volume(double step) =>
      () => unawaited(
        ref
            .read(desktopVolumeProvider.notifier)
            .set(ref.read(desktopVolumeProvider) + step),
      );

  /// Backs out of one thing at a time: the field, the full screen, the large
  /// view, the open screen, the selection. Null when there is nothing to leave.
  VoidCallback? _escape() {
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
