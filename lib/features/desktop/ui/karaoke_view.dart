/// PC : le plein écran, en karaoké ou avec la voix — les paroles en très grand,
/// et rien d'autre tant que la souris ne bouge pas.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/ui/framed_cover.dart';
import 'package:musync/features/desktop/ui/side_panel.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/key_control.dart';
import 'package:musync/features/karaoke/ui/lyrics_strip.dart';
import 'package:musync/features/karaoke/ui/voice_button.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/player_screen.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';

/// Size of the line being sung on a screen [width] wide, before the user's
/// own « Taille du texte »: read from the other end of the room.
double karaokeLyricsSize(double width) => (width * 0.036).clamp(40.0, 84.0);

class KaraokeView extends ConsumerStatefulWidget {
  const KaraokeView({super.key});

  /// How long the controls and the pointer stay once the mouse is still: no
  /// more than it takes to tell that it is.
  static const Duration idleAfter = Duration(milliseconds: 500);

  /// The same over the controls: time to aim, then to press.
  static const Duration idleOnControlsAfter = Duration(seconds: 2);

  @override
  ConsumerState<KaraokeView> createState() => _KaraokeViewState();
}

class _KaraokeViewState extends ConsumerState<KaraokeView> {
  /// What [LyricsStrip] takes at most, above the controls.
  static const double _stripRoom = 96;

  Timer? _idle;
  bool _controls = true;
  bool _onControls = false;
  bool _isPressed = false;
  Offset? _mouse;

  @override
  void initState() {
    super.initState();
    _restartIdle();
  }

  @override
  void dispose() {
    _idle?.cancel();
    super.dispose();
  }

  void _restartIdle() {
    _idle?.cancel();
    // While a button is down — the progress bar being moved — nothing goes.
    if (_isPressed) return;
    _idle = Timer(
      _onControls ? KaraokeView.idleOnControlsAfter : KaraokeView.idleAfter,
      () {
        if (mounted) setState(() => _controls = false);
      },
    );
  }

  void _wake(Offset position) {
    // Windows repeats the last position when something changes under a mouse
    // that has not moved.
    if (position == _mouse) return;
    _mouse = position;
    _restartIdle();
    if (!_controls) setState(() => _controls = true);
  }

  void _press({required bool isDown}) {
    _isPressed = isDown;
    _restartIdle();
  }

  void _overControls(bool isOver) {
    _onControls = isOver;
    if (_controls) _restartIdle();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final song = ref.watch(currentSongProvider);
    final isWriting = ref.watch(
      karaokeProvider.select((karaoke) => karaoke.lyrics != null),
    );
    final hasLyrics = ref.watch(
      currentLyricsProvider.select((lyrics) {
        final shown = lyrics.valueOrNull;
        return (shown?.synced?.isNotEmpty ?? false) ||
            (shown?.unsynced?.isNotEmpty ?? false);
      }),
    );
    return Listener(
      onPointerHover: (event) => _wake(event.position),
      onPointerDown: (event) {
        _wake(event.position);
        _press(isDown: true);
      },
      onPointerUp: (_) => _press(isDown: false),
      onPointerCancel: (_) => _press(isDown: false),
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, -0.2),
              radius: 1.1,
              colors: [
                Color.alphaBlend(
                  scheme.primaryContainer.withValues(alpha: 0.5),
                  scheme.surface,
                ),
                scheme.surface,
              ],
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              children: [
                Positioned.fill(
                  left: constraints.maxWidth * 0.08,
                  right: constraints.maxWidth * 0.08,
                  child: PlayingPanelBody(
                    panel: SidePanel.lyrics,
                    fontSize: karaokeLyricsSize(constraints.maxWidth),
                    withStrip: false,
                    // Whether they are shown or not: the mouse that aims at
                    // the button brings them.
                    coveredBelow:
                        _Controls.height + (isWriting ? _stripRoom : 0),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: _Controls.height,
                  child: Center(
                    child: _Fade(
                      // With nothing to sing yet, the wait stays in sight.
                      shown: _controls || isWriting && !hasLyrics,
                      onHover: _overControls,
                      child: const LyricsStrip(withOrigin: false),
                    ),
                  ),
                ),
                _Fading(
                  shown: _controls,
                  onHover: _overControls,
                  alignment: Alignment.topCenter,
                  child: _Header(song: song),
                ),
                _Fading(
                  shown: _controls,
                  onHover: _overControls,
                  alignment: Alignment.bottomCenter,
                  child: _Controls(song: song),
                ),
                if (!_controls)
                  // Above everything, but only for the shape of the pointer.
                  const Positioned.fill(
                    child: MouseRegion(
                      cursor: SystemMouseCursors.none,
                      opaque: false,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A band at the top or the bottom, over a veil that keeps it readable when
/// a line passes behind.
class _Fading extends StatelessWidget {
  const _Fading({
    required this.shown,
    required this.onHover,
    required this.alignment,
    required this.child,
  });

  final bool shown;
  final ValueChanged<bool> onHover;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    return Align(
      alignment: alignment,
      child: _Fade(
        shown: shown,
        onHover: onHover,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: alignment,
              end: -alignment,
              colors: [
                surface,
                surface.withValues(alpha: 0.92),
                surface.withValues(alpha: 0),
              ],
              stops: const [0, 0.65, 1],
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Fades [child] in and out; it answers to nothing while it is out.
class _Fade extends StatelessWidget {
  const _Fade({
    required this.shown,
    required this.onHover,
    required this.child,
  });

  final bool shown;
  final ValueChanged<bool> onHover;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !shown,
    child: ExcludeFocus(
      excluding: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Duration(milliseconds: shown ? 120 : 160),
        child: MouseRegion(
          onEnter: (_) => onHover(true),
          onExit: (_) => onHover(false),
          child: child,
        ),
      ),
    ),
  );
}

class _Header extends ConsumerWidget {
  const _Header({required this.song});

  final Song? song;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 24, 56),
      child: Row(
        children: [
          if (song case final song?) ...[
            FramedThumbnail(songId: song.id, size: 64, radius: 10),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ] else
            const Spacer(),
          const SizedBox(width: 16),
          const SingingMode(),
          const SizedBox(width: 12),
          if (ref.watch(karaokeProvider.select((it) => it.isOn))) ...[
            const KeyControl(iconSize: 28),
            const SizedBox(width: 8),
          ],
          const VoiceButton(iconSize: 28),
          const SizedBox(width: 4),
          IconButton(
            iconSize: 28,
            icon: const Icon(Icons.fullscreen_exit),
            tooltip: 'Quitter le plein écran (Échap)',
            onPressed: ref.read(fullScreenProvider.notifier).leave,
          ),
        ],
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.song});

  /// About what it takes, with its margins.
  static const double height = 168;

  final Song? song;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 72, 32, 24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const PlayerControls(compact: true),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: PlayerSeekBar(song: song, inline: true),
        ),
      ],
    ),
  );
}
