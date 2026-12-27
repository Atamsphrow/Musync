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
import 'package:musync/core/ui/line_change.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_platform.dart';
import 'package:musync/features/lyrics/romanization/romanization_provider.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/notification_lyric_line.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/karaoke_separators.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';
import 'package:musync/features/player/ui/widgets/karaoke_math.dart';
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

/// Le mot de [line] en cours à [position] : le dernier commencé, -1 avant
/// le premier.
int lockWordIndexAt(LyricLine line, Duration position) {
  var index = -1;
  for (var i = 0; i < line.words.length; i++) {
    if (line.words[i].start <= position) {
      index = i;
    } else {
      break;
    }
  }
  return index;
}

/// How the page lights the current line: the same choice as the lyrics
/// view (Apparence › karaoké).
enum LockKaraokeMode {
  /// The whole line at once, line by line.
  line,

  /// Each word lights up whole the moment it starts.
  word,

  /// Each word fills letter by letter as it is sung.
  sweep,
}

/// The mode for [appearance]: karaoké off is line by line.
LockKaraokeMode lockKaraokeMode(LyricsAppearance appearance) =>
    !appearance.karaokeAnimations
    ? LockKaraokeMode.line
    : appearance.karaokeAnimationStyle == KaraokeAnimationStyle.sweep
    ? LockKaraokeMode.sweep
    : LockKaraokeMode.word;

/// The current line as plain text in reading order, laid out exactly like
/// the line-by-line display — every letter bold, only the colour moves:
/// sung in [sung], to come in [unsung]. In [LockKaraokeMode.sweep] the word
/// being sung splits at the letter reached; in [LockKaraokeMode.word] it
/// lights whole; in [LockKaraokeMode.line] the whole line is lit.
List<TextSpan> lockKaraokeSpans(
  LyricLine line, {
  required LockKaraokeMode mode,
  required Duration position,
  required TextStyle sung,
  required TextStyle unsung,
}) {
  final units = karaokeWordUnits(line);
  if (mode == LockKaraokeMode.line || units.isEmpty) {
    return [TextSpan(text: line.text.trim(), style: sung)];
  }
  final spans = <TextSpan>[];
  var previousReached = false;
  for (final unit in units) {
    if (unit.separatorBefore.isNotEmpty) {
      spans.add(
        TextSpan(
          text: unit.separatorBefore,
          style: previousReached ? sung : unsung,
        ),
      );
    }
    final started = unit.start <= position;
    final done = unit.end <= position;
    if (!started) {
      spans.add(TextSpan(text: unit.text, style: unsung));
    } else if (done || mode == LockKaraokeMode.word) {
      spans.add(TextSpan(text: unit.text, style: sung));
    } else {
      final fraction = wordSweepFraction(word: unit.asWord, position: position);
      final cut = (unit.text.length * fraction).round().clamp(
        0,
        unit.text.length,
      );
      spans.add(TextSpan(text: unit.text.substring(0, cut), style: sung));
      spans.add(TextSpan(text: unit.text.substring(cut), style: unsung));
    }
    previousReached = started;
  }
  return spans;
}

/// The page's route: no transition — sliding in over the library would
/// show the library over a locked phone for the length of the animation.
Route<void> _lockRoute({bool fromNotification = false}) => PageRouteBuilder<void>(
  transitionDuration: Duration.zero,
  reverseTransitionDuration: Duration.zero,
  pageBuilder: (_, _, _) =>
      LockLyricsScreen(fromNotification: fromNotification),
);

/// Ouvre la page depuis l'app (bouton « Veille paroles » du lecteur).
Future<void> openLockLyrics(BuildContext context) =>
    Navigator.of(context).push(_lockRoute());

/// Ouvre la page depuis la notification : Musync revient devant, par-dessus
/// le verrouillage s'il le faut.
///
/// The page is pushed first; only the page itself turns « show over the
/// lock screen » on, then brings Musync forward — so nothing but the page
/// is ever shown over a locked phone.
Future<void> openLockLyricsFromNotification() async {
  // The same button closes it: a toggle, like the bubble's.
  if (LockLyricsScreen.isOpen) {
    await LockLyricsScreen._current?._close();
    return;
  }
  final navigator = appNavigatorKey.currentState;
  if (navigator == null) return;
  await navigator.push(_lockRoute(fromNotification: true));
}

class LockLyricsScreen extends ConsumerStatefulWidget {
  const LockLyricsScreen({super.key, this.fromNotification = false});

  /// Opened from the notification: Musync was in the background, and the
  /// page brings it forward once it is on top.
  final bool fromNotification;

  /// Vrai tant que la page est montée : le bouton de la notification la
  /// ferme au lieu d'en ouvrir une deuxième, et change de libellé.
  static bool get isOpen => openNotifier.value;
  static final ValueNotifier<bool> openNotifier = ValueNotifier(false);
  static _LockLyricsScreenState? _current;

  @override
  ConsumerState<LockLyricsScreen> createState() => _LockLyricsScreenState();
}

class _LockLyricsScreenState extends ConsumerState<LockLyricsScreen>
    with RouteAware {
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
    LockLyricsScreen.openNotifier.value = true;
    LockLyricsScreen._current = this;
    unawaited(ScreenAwake.acquire());
    unawaited(_showOverLock());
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

  Future<void> _showOverLock() async {
    await LockLyricsPlatform.setShowOverLock(true);
    if (widget.fromNotification) await LockLyricsPlatform.bringToFront();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is ModalRoute<void>) appRouteObserver.subscribe(this, route);
  }

  /// Something opened above the page (a notification, the assistant…):
  /// off the lock screen until it is gone, so a locked phone never shows
  /// anything of Musync but this page.
  @override
  void didPushNext() =>
      unawaited(LockLyricsPlatform.setShowOverLock(false));

  @override
  void didPopNext() {
    if (!_closed) unawaited(LockLyricsPlatform.setShowOverLock(true));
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
    _leave();
    unawaited(_release());
  }

  /// Takes this very page off, even with another one above it: a plain pop
  /// would take that one away and leave this one, closed for good.
  void _leave() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route == null || route.isCurrent) {
      // pop, not maybePop: this page's own PopScope refuses maybePop.
      navigator.pop();
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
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
    appRouteObserver.unsubscribe(this);
    LockLyricsScreen.openNotifier.value = false;
    if (LockLyricsScreen._current == this) LockLyricsScreen._current = null;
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
    final shown = ref.watch(shownLyricsProvider);
    final raw = shown.song?.id == song?.id ? shown.synced : null;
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
                    // A line of more or fewer rows makes room softly.
                    child: AnimatedSize(
                      duration: LineChange.comesIn,
                      curve: Curves.easeOutCubic,
                      clipBehavior: Clip.none,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LineChange(
                            id: (song?.id, index),
                            child: _CurrentLine(
                              synced: raw,
                              index: index,
                              fallback: lines.current,
                              opacity: opacity,
                            ),
                          ),
                          if (settings.lockShowNext && lines.next != null) ...[
                            const SizedBox(height: 20),
                            LineChange(
                              id: (song?.id, index),
                              child: Text(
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
                            ),
                          ],
                        ],
                      ),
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
      final mode = lockKaraokeMode(ref.watch(lyricsAppearanceProvider));
      if (mode != LockKaraokeMode.line &&
          line.hasWordTimings &&
          karaokeWordSeparators(line) != null) {
        final position =
            ref.watch(lyricPositionProvider).valueOrNull ?? Duration.zero;
        // Plain text spans, word after word in reading order: the
        // animated line's floating, swelling words came apart here.
        return Text.rich(
          TextSpan(
            children: lockKaraokeSpans(
              line,
              mode: mode,
              position: position,
              sung: style,
              unsung: style.copyWith(
                color: Colors.white.withValues(alpha: opacity * 0.4),
              ),
            ),
          ),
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
