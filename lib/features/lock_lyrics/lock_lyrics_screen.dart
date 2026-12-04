/// Veille paroles : une page plein écran, noire, par-dessus l'écran
/// verrouillé pendant la lecture — la ligne en cours en grand (mot à mot
/// quand les paroles le permettent), la suivante en dessous.
///
/// Lancée exprès (bouton du lecteur, ou de la notification), jamais seule.
/// Se ferme à la fin de la file, après quelques minutes de pause, ou au
/// déverrouillage. L'écran reste allumé tant qu'elle est là.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/services/screen_awake.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_platform.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/notification_lyric_line.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/karaoke_animated_line.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';

/// L'opacité du texte selon le réglage de luminosité (faible, moyenne,
/// normale) : sur fond noir, un texte moins vif fatigue moins et marque
/// moins l'écran.
double lockTextOpacity(int brightness) =>
    const [0.35, 0.6, 0.92][brightness.clamp(0, 2)];

/// Le décalage anti-marquage : quelques pixels, tirés au hasard.
Offset lockBurnInOffset(Random random, {double range = 12}) => Offset(
  (random.nextDouble() * 2 - 1) * range,
  (random.nextDouble() * 2 - 1) * range,
);

/// La ligne en cours et la suivante à afficher. « ♪ » pendant un passage
/// instrumental (avant la 1re ligne, ou une ligne vide) ; pas de suivante
/// après la dernière.
({String current, String? next}) lockLines(SyncedLyrics? synced, int? index) {
  if (synced == null || synced.isEmpty) {
    return (current: kInstrumentalMark, next: null);
  }
  String text(int i) {
    final t = synced.lines[i].text.trim();
    return t.isEmpty ? kInstrumentalMark : t;
  }

  if (index == null || index < 0) {
    return (current: kInstrumentalMark, next: text(0));
  }
  final i = index.clamp(0, synced.length - 1);
  return (
    current: text(i),
    next: i + 1 < synced.length ? text(i + 1) : null,
  );
}

/// Ouvre la page depuis l'app (bouton « Veille paroles » du lecteur).
Future<void> openLockLyrics(BuildContext context) => Navigator.of(context)
    .push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => const LockLyricsScreen(),
      ),
    );

/// Ouvre la page depuis la notification : Musync revient devant, par-dessus
/// le verrouillage s'il le faut.
Future<void> openLockLyricsFromNotification() async {
  await LockLyricsPlatform.setShowOverLock(true);
  await LockLyricsPlatform.bringToFront();
  final navigator = appNavigatorKey.currentState;
  if (navigator == null) return;
  // Already open: nothing to stack.
  if (LockLyricsScreen.isOpen) return;
  await navigator.push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => const LockLyricsScreen(),
    ),
  );
}

class LockLyricsScreen extends ConsumerStatefulWidget {
  const LockLyricsScreen({super.key});

  /// Vrai tant que la page est montée : le bouton de la notification n'en
  /// ouvre pas une deuxième.
  static bool isOpen = false;

  @override
  ConsumerState<LockLyricsScreen> createState() => _LockLyricsScreenState();
}

class _LockLyricsScreenState extends ConsumerState<LockLyricsScreen> {
  final Random _random = Random();
  Offset _shift = Offset.zero;
  Timer? _shiftTimer;
  Timer? _pauseTimer;
  Timer? _controlsTimer;
  bool _controls = false;
  bool _closed = false;
  StreamSubscription<void>? _unlockSub;
  StreamSubscription<PlayerState>? _stateSub;

  /// Toutes les minutes, la ligne bouge de quelques pixels.
  static const Duration _shiftEvery = Duration(minutes: 1);

  /// Les commandes restent visibles tant de secondes après un toucher.
  static const Duration _controlsFor = Duration(seconds: 4);

  @override
  void initState() {
    super.initState();
    LockLyricsScreen.isOpen = true;
    unawaited(ScreenAwake.acquire());
    unawaited(LockLyricsPlatform.setShowOverLock(true));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    _shiftTimer = Timer.periodic(_shiftEvery, (_) {
      if (mounted) setState(() => _shift = lockBurnInOffset(_random));
    });
    // Unlocked: the page has done its job, the phone is in hand again.
    _unlockSub = LockLyricsPlatform.unlocked.listen((_) => _close());
    final service = ref.read(audioPlayerServiceProvider);
    // The end of the queue.
    _stateSub = service.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) _close();
    });
    ref.listenManual(isPlayingProvider, (_, playing) => _watchPause(playing));
    _watchPause(ref.read(isPlayingProvider));
  }

  void _watchPause(bool playing) {
    _pauseTimer?.cancel();
    _pauseTimer = null;
    if (playing) return;
    final minutes =
        ref.read(playbackSettingsProvider).lockCloseAfterPauseMinutes;
    _pauseTimer = Timer(Duration(minutes: minutes), _close);
  }

  /// Leaves the mode: off the lock screen first — never a glimpse of the
  /// rest of Musync over a locked phone — then the page goes.
  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    // Off the lock screen first (bounded: a platform that never answers
    // must not keep the page up), then the page goes, then the rest.
    await LockLyricsPlatform.setShowOverLock(false)
        .timeout(const Duration(seconds: 1), onTimeout: () {});
    // pop, not maybePop: this page's own PopScope refuses maybePop.
    if (mounted) Navigator.of(context).pop();
    unawaited(_release());
  }

  Future<void> _release() async {
    _shiftTimer?.cancel();
    _pauseTimer?.cancel();
    _controlsTimer?.cancel();
    unawaited(_unlockSub?.cancel());
    unawaited(_stateSub?.cancel());
    await LockLyricsPlatform.setShowOverLock(false);
    await ScreenAwake.release();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  @override
  void dispose() {
    LockLyricsScreen.isOpen = false;
    if (!_closed) {
      _closed = true;
      unawaited(_release());
    }
    super.dispose();
  }

  void _showControls() {
    _controlsTimer?.cancel();
    setState(() => _controls = true);
    _controlsTimer = Timer(_controlsFor, () {
      if (mounted) setState(() => _controls = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(playbackSettingsProvider);
    final song = ref.watch(currentSongProvider);
    final pair = ref.watch(currentLyricsProvider).valueOrNull;
    final raw = pair?.song?.id == song?.id ? pair?.synced : null;
    final index = ref.watch(currentLineIndexProvider).valueOrNull;
    final opacity = lockTextOpacity(settings.lockBrightness);
    final lines = lockLines(raw, index);

    return PopScope(
      // Back never leaves to the rest of Musync over a locked phone: it
      // closes the mode, which takes the page off the lock screen first.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _showControls,
          child: Stack(
            children: [
              Center(
                child: Transform.translate(
                  offset: _shift,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _CurrentLine(
                          synced: raw,
                          index: index,
                          fallback: lines.current,
                          opacity: opacity,
                        ),
                        if (settings.lockShowNext && lines.next != null) ...[
                          const SizedBox(height: 20),
                          Text(
                            lines.next!,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(
                                alpha: opacity * 0.45,
                              ),
                              fontSize: 20,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              _Controls(
                visible: _controls,
                opacity: opacity,
                onAction: _showControls,
                onQuit: () => unawaited(_close()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The current line in large type — word by word when its words are timed.
class _CurrentLine extends ConsumerWidget {
  final SyncedLyrics? synced;
  final int? index;
  final String fallback;
  final double opacity;

  const _CurrentLine({
    required this.synced,
    required this.index,
    required this.fallback,
    required this.opacity,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = TextStyle(
      color: Colors.white.withValues(alpha: opacity),
      fontSize: 34,
      fontWeight: FontWeight.w700,
      height: 1.25,
    );
    final lyrics = synced;
    final i = index;
    if (lyrics != null && i != null && i >= 0 && i < lyrics.length) {
      final line = ref.watch(karaokeLyricsProvider(lyrics)).lines[i];
      if (line.hasWordTimings) {
        final word = ref.watch(currentWordIndexProvider).valueOrNull;
        return AnimatedKaraokeLine(
          line: line,
          wordIndex: word?.lineIndex == i ? word!.wordIndex : -1,
          sungStyle: style,
          unsungStyle: style.copyWith(
            color: Colors.white.withValues(alpha: opacity * 0.4),
            fontWeight: FontWeight.w500,
          ),
          // No seeking from the lock screen: a stray touch must not jump.
          onWordTap: (_) {},
          textAlign: TextAlign.center,
        );
      }
    }
    return Text(fallback, textAlign: TextAlign.center, style: style);
  }
}

/// Play/pause, previous, next and quit — shown a few seconds after a touch.
class _Controls extends ConsumerWidget {
  final bool visible;
  final double opacity;
  final VoidCallback onAction;
  final VoidCallback onQuit;

  const _Controls({
    required this.visible,
    required this.opacity,
    required this.onAction,
    required this.onQuit,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(audioPlayerServiceProvider);
    final playing = ref.watch(isPlayingProvider);
    final color = Colors.white.withValues(alpha: max(opacity, 0.6));
    Widget button(IconData icon, String tooltip, VoidCallback onPressed) =>
        IconButton(
          icon: Icon(icon, color: color, size: 36),
          tooltip: tooltip,
          onPressed: visible
              ? () {
                  onAction();
                  onPressed();
                }
              : null,
        );
    return Positioned(
      left: 0,
      right: 0,
      bottom: 48,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  button(
                    Icons.skip_previous,
                    'Précédent',
                    () => unawaited(service.previous()),
                  ),
                  button(
                    playing ? Icons.pause : Icons.play_arrow,
                    playing ? 'Pause' : 'Lecture',
                    () => unawaited(service.togglePlayPause()),
                  ),
                  button(
                    Icons.skip_next,
                    'Suivant',
                    () => unawaited(service.next()),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: visible ? onQuit : null,
                icon: Icon(Icons.close, color: color),
                label: Text('Quitter', style: TextStyle(color: color)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
