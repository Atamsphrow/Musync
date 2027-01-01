import 'dart:async';
import 'dart:io';

import 'package:musync/features/lyrics/romanization/romanization_provider.dart';
import 'package:musync/features/player/ui/open_player.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/core/utils/audio_file_replace.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/id3_writer.dart';
import 'package:musync/core/services/screen_awake.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/theme/app_theme.dart';
import 'package:musync/core/theme/artwork_scheme_provider.dart';
import 'package:musync/core/utils/duration_format.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/ui/widgets/song_artwork.dart';
import 'package:musync/features/library/providers/favorites_provider.dart';
import 'package:musync/core/services/media_store.dart';
import 'package:musync/core/services/permission_service.dart';
import 'package:musync/features/lyrics/data/lyrics_mismatch_store.dart';
import 'package:musync/features/lyrics/providers/search_provider.dart';
import 'package:musync/features/lyrics/providers/tag_change_provider.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';
import 'package:musync/features/settings/providers/backup_provider.dart';
import 'package:musync/features/player/data/artwork_bytes_cache.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_screen.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';
import 'package:musync/features/player/ui/widgets/marquee_text.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:musync/features/bubble/ui/lyrics_bubble_button.dart';
import 'package:musync/features/player/providers/sleep_timer_provider.dart';
import 'package:musync/features/player/ui/widgets/sleep_timer_button.dart';
import 'package:musync/features/player/ui/queue_screen.dart';
import 'package:musync/features/player/ui/queues_sheet.dart';
import 'package:musync/features/sync_editor/providers/sync_editor_provider.dart';

/// Full-screen now-playing view.
///
/// Re-tints itself from the cover art of whatever is playing — the second half
/// of the Material You story, the first being the wallpaper palette the rest of
/// the app follows.
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key});

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with RouteAware, SingleTickerProviderStateMixin {
  bool _showLyrics = false;

  /// Whether this route is registered with the app's route observer.
  bool _routeSubscribed = false;

  /// Captured while the element is alive: `ref.read` is forbidden once the
  /// element starts unmounting, so `dispose()` must not go through `ref`.
  /// The provider is not autoDispose, so this never goes stale.
  StateController<bool>? _playerVisible;

  /// The floating bubble hides while this screen is visible: it already
  /// shows the synced lyrics itself.
  ///
  /// Published right after the current frame's build: the route callbacks
  /// arrive in the middle of it, where a provider must not change.
  void _publishPlayerVisible(bool visible) {
    final target = _playerVisible;
    scheduleMicrotask(() {
      if (target != null && target.mounted) target.state = visible;
    });
  }

  @override
  void didPush() => _publishPlayerVisible(true);

  @override
  void didPop() => _publishPlayerVisible(false);

  @override
  void didPushNext() => _publishPlayerVisible(false);

  @override
  void didPopNext() => _publishPlayerVisible(true);

  void _toggleLyrics() {
    setState(() => _showLyrics = !_showLyrics);
    _syncScreenAwake();
  }

  /// Whether this screen currently holds the display awake (lyrics
  /// pane up). Mirrors [_showLyrics]; kept as a field so dispose can
  /// release exactly what was acquired.
  bool _screenAwakeHeld = false;

  /// Lyrics are read, not glanced at: while the lyrics pane (plain or
  /// synced) is showing, the display stays on; the cover pane and
  /// leaving the screen hand it back. See [ScreenAwake].
  void _syncScreenAwake() {
    if (_showLyrics == _screenAwakeHeld) return;
    _screenAwakeHeld = _showLyrics;
    if (_screenAwakeHeld) {
      unawaited(ScreenAwake.acquire());
    } else {
      unawaited(ScreenAwake.release());
    }
  }

  // ── Swipe down to minimise (T8) ──
  //
  // Bound to the top bar and the artwork rather than the whole screen: the
  // lyrics pane scrolls, and a page that closed itself on a scroll gesture
  // would be unusable exactly where the user reads longest.

  /// How far the screen has been dragged down, in logical pixels.
  ///
  /// The screen follows the finger. The first version only watched the release
  /// velocity, so nothing moved while dragging and a slow, deliberate pull did
  /// nothing at all — the gesture read as broken rather than as unavailable.
  ///
  /// A notifier (see [_onDragUpdate]): only the page's translation
  /// listens to it, never the whole build.
  final ValueNotifier<double> _dragOffset = ValueNotifier<double>(0);

  /// Minimum fling speed (logical pixels per second) for a horizontal swipe
  /// on the cover/lyrics pane. Below it, the gesture is ignored: slow drags
  /// belong to whoever else might want them.
  static const _queueSwipeVelocity = 500.0;

  /// The queue panel and this page slide together, like Musicolet: the
  /// panel enters from the left and pushes the page right, in lockstep.
  /// 0 = panel hidden off-screen left, page in place; 1 = panel fully
  /// open, page fully pushed off-screen right. Driven directly by the
  /// drag, snapped open/closed on release.
  late final AnimationController _queueController;

  /// Horizontal distance dragged during the current gesture (px, + = right).
  /// Decides on release whether this was a queue pull (right) or a
  /// queues-sheet fling (left).
  double _queueDragDx = 0;

  bool get _queueOpen => _queueController.value > 0.5;

  /// Whether the queue panel has settled open, for [PopScope.canPop].
  ///
  /// `canPop` is read at build time, and the panel slides without
  /// rebuilding the screen (only the AnimatedBuilder's transform moves).
  /// Computing it from [_queueOpen] in build therefore froze it at
  /// whatever it was the last time something else rebuilt the screen —
  /// almost always « closed » — so Back left the player with the panel
  /// still open instead of closing the panel. The status listener below
  /// rebuilds once per settle, never per frame.
  bool _queuePanelSettledOpen = false;

  void _onQueueStatus(AnimationStatus status) {
    // Read the value, never the status: `animateTo(0)` — how the panel
    // closes — ends on `completed`, not `dismissed` (animateTo always runs
    // « forward »). Reading the status left the panel « open » after its
    // first close, so canPop stayed false: the swipe down to minimise was
    // refused and the page stayed stuck halfway down.
    if (_queueController.isAnimating) return;
    final open = _queueController.value > 0.5;
    if (open != _queuePanelSettledOpen && mounted) {
      setState(() => _queuePanelSettledOpen = open);
    }
  }

  void _openQueue() => _queueController.animateTo(
        1,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );

  void _closeQueue() => _queueController.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );

  /// Panel value when the return swipe (on the queue list) started: the
  /// drag moves the panel relative to it, exactly like the opening pull
  /// moves it from wherever it was.
  double _panelDragStartValue = 1;

  void _onPanelDragStart() {
    _queueController.stop();
    _panelDragStartValue = _queueController.value;
  }

  void _onPanelDragUpdate(double dx, double dy) {
    final width = MediaQuery.sizeOf(context).width;
    if (width <= 0) return;
    _queueController.value =
        (_panelDragStartValue + dx / width).clamp(0.0, 1.0);
  }

  void _onPanelDragEnd(double dx, double velocityX) {
    // Same snap rule as the panel header's drag: a leftward flick closes
    // however far it got; a slow drag closes past the same point.
    if (velocityX <= -_queueSwipeVelocity || _queueController.value < 0.6) {
      _closeQueue();
    } else {
      _openQueue();
    }
  }

  void _onQueueDragStart(DragStartDetails details) {
    _queueController.stop();
    _queueDragDx = 0;
  }

  void _onQueueDragUpdate(DragUpdateDetails details) {
    final width = MediaQuery.sizeOf(context).width;
    if (width <= 0) return;
    _queueDragDx += details.delta.dx;
    // Only rightward pulls open the panel; leftward drags are left for the
    // queues sheet (handled on release).
    if (_queueDragDx > 0 || _queueController.value > 0) {
      _queueController.value =
          (_queueController.value + details.delta.dx / width).clamp(0.0, 1.0);
    }
  }

  /// Glissement horizontal sur la zone pochette/paroles : vers la droite,
  /// la file d'attente en cours (suit le doigt). Vers la gauche, plus rien :
  /// les files d'attente enregistrées s'ouvrent depuis le menu ⋯ Plus.
  void _onHorizontalSwipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_queueDragDx > 0 || _queueController.value > 0) {
      // A rightward pull (or a release mid-panel): snap the panel.
      if (velocity >= _queueSwipeVelocity || _queueController.value > 0.4) {
        _openQueue();
      } else {
        _closeQueue();
      }
    }
    _queueDragDx = 0;
  }

  /// Distance past which letting go dismisses, however slowly the finger moved.
  static const double _dismissDistance = 110;

  /// Release speed that dismisses on its own, for a quick flick that never
  /// travels far. Lower than it was: 300 px/s is a brisk gesture, not a casual
  /// one.
  static const double _dismissVelocity = 180;

  void _onDragUpdate(DragUpdateDetails details) {
    // Downward only. Dragging up on a screen that cannot go up should do
    // nothing rather than rubber-band.
    //
    // No setState: this fires per pointer event, and a setState rebuilt
    // the whole screen (theme, panes, controls) for what is only the
    // page following the finger down. The notifier feeds the same
    // AnimatedBuilder that drives the queue panel's push.
    _dragOffset.value =
        (_dragOffset.value + details.delta.dy).clamp(0.0, 400.0).toDouble();
  }

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_dragOffset.value >= _dismissDistance ||
        velocity >= _dismissVelocity) {
      unawaited(
        Navigator.maybePop(context).then((_) {
          // A refused pop (the queue panel was open: Back closes it first)
          // must not leave the page hanging where the finger let go.
          if (!mounted) return;
          if (ModalRoute.of(context)?.isCurrent ?? false) {
            _dragOffset.value = 0;
          }
        }),
      );
      return;
    }
    // Not far enough: snap back, so an abandoned gesture leaves no trace.
    _dragOffset.value = 0;
  }

  bool _started = false;

  /// Whether the queue panel's list has been built yet. It is NOT built
  /// on the first frame: the panel sits fully off-screen, and its rows
  /// were pure cost on the opening frame — with the theme lerp below,
  /// one of the two suspects for the entrance slide freezing midway.
  /// The list mounts on the first opening pull, or quietly just after
  /// the entrance transition ends, whichever comes first.
  ///
  /// A notifier, NOT a bool + setState: flipping it must rebuild only
  /// the panel's content (a ValueListenableBuilder inside the panel),
  /// never the whole screen — a screen-wide setState at 450 ms landed
  /// right at the end of the entrance slide.
  final ValueNotifier<bool> _panelContentBuilt = ValueNotifier<bool>(false);
  Timer? _panelMountTimer;

  /// False for the very first frame: the artwork theme applies
  /// instantly there. Arming the 500 ms animation only afterwards means
  /// a scheme that resolves a beat after the push swaps the tint in one
  /// step instead of lerping the whole tree through the entrance slide;
  /// the animation still serves its purpose — a smooth retint when the
  /// track changes under an already-open player.
  bool _themeAnimArmed = false;

  /// Memoised player theme: `AppTheme.fromScheme` runs again only when
  /// the scheme itself changes. Without this, every build of this
  /// screen created a fresh ThemeData — and if it compared unequal to
  /// the previous one (the button styles are rebuilt per call), the
  /// AnimatedTheme below restarted a 500 ms lerp of the whole tree on
  /// ANY rebuild, mid-slide included.
  ColorScheme? _themeSource;
  ThemeData? _themeData;

  ThemeData _themeFor(ColorScheme scheme) {
    final cached = _themeData;
    if (cached != null && _themeSource == scheme) return cached;
    _themeSource = scheme;
    return _themeData = AppTheme.fromScheme(scheme);
  }

  void _mountPanelWhenOpening() {
    if (!_panelContentBuilt.value && _queueController.value > 0) {
      _panelContentBuilt.value = true;
    }
  }

  @override
  void initState() {
    super.initState();
    _queueController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
      value: 0,
    );
    _queueController.addListener(_mountPanelWhenOpening);
    _queueController.addStatusListener(_onQueueStatus);
    _panelMountTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted && !_panelContentBuilt.value) {
        _panelContentBuilt.value = true;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Deliberately NO setState: arming through setState rebuilt the
      // whole screen on frame 2, mid-slide — the same cost this flag
      // exists to avoid. The flag only matters when the theme next
      // changes, and that change triggers a build that reads it.
      _themeAnimArmed = true;
    });
  }

  @override
  void dispose() {
    _panelMountTimer?.cancel();
    _panelContentBuilt.dispose();
    _dragOffset.dispose();
    if (_screenAwakeHeld) {
      _screenAwakeHeld = false;
      unawaited(ScreenAwake.release());
    }
    _queueController.removeListener(_mountPanelWhenOpening);
    _queueController.removeStatusListener(_onQueueStatus);
    _queueController.dispose();
    if (_routeSubscribed) {
      _publishPlayerVisible(false);
      appRouteObserver.unsubscribe(this);
      _routeSubscribed = false;
    }
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Route arguments aren't readable until the route is in the tree, and this
    // must not re-fire on every dependency change or reopening the screen would
    // restart the track.
    if (_started) return;
    _started = true;

    // Before anything publishes: ref.read is still legal here, it will not
    // be in dispose().
    _playerVisible ??= ref.read(playerScreenVisibleProvider.notifier);

    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is! SongRouteArgs) return;

    startSong(context, ref, args);
    // The floating bubble hides while this screen is visible (RouteAware
    // callbacks below publish the changes). subscribe() does not replay the
    // push, so the already-here route is published explicitly.
    final route = ModalRoute.of(context);
    if (route != null && !_routeSubscribed) {
      appRouteObserver.subscribe(this, route);
      _routeSubscribed = true;
      _publishPlayerVisible(route.isCurrent);
    }
  }

  @override
  Widget build(BuildContext context) {
    final song = ref.watch(currentSongProvider);
    final baseScheme = Theme.of(context).colorScheme;

    // Falls back to the app scheme for tracks with no embedded art.
    final artworkScheme = song == null
        ? null
        : ref
              .watch(
                artworkSchemeProvider(
                  ArtworkSchemeRequest(
                    songId: song.id,
                    brightness: baseScheme.brightness,
                  ),
                ),
              )
              .valueOrNull;

    return AnimatedTheme(
      data: _themeFor(artworkScheme ?? baseScheme),
      duration: _themeAnimArmed
          ? const Duration(milliseconds: 500)
          : Duration.zero,
      child: Builder(builder: (context) => _buildContent(context, song)),
    );
  }

  Widget _buildContent(BuildContext context, Song? song) {
    final scheme = Theme.of(context).colorScheme;

    // P8 / T6. The rule is asymmetric, and the asymmetry is the point.
    //
    // Going *in* by tapping the artwork works for every track, whatever it
    // carries — that is how Musicolet behaves and how a cover reads: as a
    // button to the words behind it.
    //
    // Coming *back* by tapping the lyrics only works when they are plain. A
    // synchronised pane scrolls and follows the music, so a tap on it means
    // "let me look at this", not "take me away"; the top-bar button is the way
    // out there.
    final hasSyncedLyrics =
        ref.watch(currentLyricsProvider).valueOrNull?.synced != null;
    final tapOnLyrics = hasSyncedLyrics ? null : _toggleLyrics;

    return PopScope(
      // Back closes the queue panel instead of leaving the player.
      canPop: !_queuePanelSettledOpen && !_queueOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _queueOpen) _closeQueue();
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Stack(
          children: [
            // Musicolet-style push: the page itself slides right, in
            // lockstep with the queue panel entering from the left — the
            // two tile the screen instead of one covering the other.
            // AnimatedBuilder with the page as `child`, so a drag tick
            // rebuilds only this Transform, not the page under it.
            AnimatedBuilder(
              animation: Listenable.merge([_queueController, _dragOffset]),
              builder: (context, child) {
                final width = MediaQuery.sizeOf(context).width;
                return Transform.translate(
                  offset: Offset(
                    width * _queueController.value,
                    _dragOffset.value,
                  ),
                  child: child,
                );
              },
              child: SafeArea(
                child: Column(
                  children: [
                    GestureDetector(
                      onVerticalDragUpdate: _onDragUpdate,
                      onVerticalDragEnd: _onDragEnd,
                      child: _TopBar(
                        song: song,
                        showLyrics: _showLyrics,
                        onToggleLyrics: _toggleLyrics,
                      ),
                    ),
                    Expanded(
                      child: GestureDetector(
                        // Opaque: the whole pane answers, not only the pixels the
                        // child fills. The inner panes keep their own gestures —
                        // a vertical scroll still scrolls, a tap still taps; only
                        // horizontal drags reach here: right pulls the queue
                        // panel in (it follows the finger); left does nothing.
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragStart: _onQueueDragStart,
                        onHorizontalDragUpdate: _onQueueDragUpdate,
                        onHorizontalDragEnd: _onHorizontalSwipe,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: _showLyrics
                        ? GestureDetector(
                            key: const ValueKey('lyrics'),
                            // Opaque, so the whole pane answers — not only the
                            // pixels a child happens to occupy. The default
                            // (`deferToChild`) meant that on a track with no
                            // lyrics, where the pane is mostly empty space around
                            // a "Chercher en ligne" button, tapping anywhere but
                            // that button did nothing and there was no way back
                            // to the cover.
                            //
                            // The button still wins: a child's gesture is
                            // resolved before its parent's.
                            behavior: HitTestBehavior.opaque,
                            onTap: tapOnLyrics,
                            child: LyricsPane(song: song),
                          )
                        : ArtworkPane(
                            song: song,
                            key: const ValueKey('artwork'),
                            // Always available: every track's cover opens its words.
                            onTap: song == null ? null : _toggleLyrics,
                            onVerticalDragUpdate: _onDragUpdate,
                            onVerticalDragEnd: _onDragEnd,
                          ),
                  ),
                ),
              ),
              if (song != null) _SongTitle(song: song),
              const SizedBox(height: 8),
              PlayerSeekBar(song: song),
              const SizedBox(height: 4),
              const PlayerControls(),
              const SizedBox(height: 8),
              _PlayerActions(song: song, onOpenQueue: _openQueue),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
            // The queue panel: enters from the left, pushing the page.
            _QueueSlidePanel(
              controller: _queueController,
              contentBuilt: _panelContentBuilt,
              onClose: _closeQueue,
              onDragSwipeStart: _onPanelDragStart,
              onDragSwipeUpdate: _onPanelDragUpdate,
              onDragSwipeEnd: _onPanelDragEnd,
            ),
          ],
        ),
      ),
    );
  }
}

/// The queue as a swipe-in panel: follows the finger while dragging, snaps
/// open/closed on release. Same content as the [QueueScreen] route.
class _QueueSlidePanel extends StatelessWidget {
  final AnimationController controller;

  /// Whether the queue list may be built (see `_panelContentBuilt` in
  /// the screen state): the list is the panel's only heavy part, and it
  /// used to be built — laid out, scrolled to the current track — on
  /// the very frame the screen was still sliding in, while fully
  /// off-screen. A listenable, so flipping it rebuilds only the list
  /// slot below, not the screen.
  final ValueListenable<bool> contentBuilt;
  final VoidCallback onClose;

  /// The return swipe on the list, forwarded to the screen state, which
  /// drives [controller] with it — the panel (and the page behind it)
  /// follow the finger back, mirroring the opening pull.
  final VoidCallback onDragSwipeStart;
  final void Function(double dx, double dy) onDragSwipeUpdate;
  final void Function(double dx, double velocityX) onDragSwipeEnd;

  const _QueueSlidePanel({
    required this.controller,
    required this.contentBuilt,
    required this.onClose,
    required this.onDragSwipeStart,
    required this.onDragSwipeUpdate,
    required this.onDragSwipeEnd,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        // Fully off-screen left when closed; slides in left-to-right,
        // following the finger, as the value goes 0 → 1.
        final width = MediaQuery.sizeOf(context).width;
        return Transform.translate(
          offset: Offset(-width * (1 - controller.value), 0),
          child: child,
        );
      },
      child: Material(
        color: scheme.surface,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                // Drag the header left to close, finger-following.
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (details) {
                  final width = MediaQuery.sizeOf(context).width;
                  if (width <= 0) return;
                  controller.value =
                      (controller.value + details.delta.dx / width)
                          .clamp(0.0, 1.0);
                },
                onHorizontalDragEnd: (details) {
                  final velocity = details.primaryVelocity ?? 0;
                  if (velocity <= -500 || controller.value < 0.6) {
                    onClose();
                  } else {
                    controller.animateTo(
                      1,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 16, 8),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back),
                        tooltip: 'Fermer',
                        onPressed: onClose,
                      ),
                      Expanded(
                        child: QueueSummaryTitle(style: textTheme.titleLarge),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ValueListenableBuilder<bool>(
                  valueListenable: contentBuilt,
                  builder: (context, built, _) => built
                      ? QueueListBody(
                          onDragSwipeStart: onDragSwipeStart,
                          onDragSwipeUpdate: onDragSwipeUpdate,
                          onDragSwipeEnd: onDragSwipeEnd,
                        )
                      : const SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends ConsumerWidget {
  final Song? song;
  final bool showLyrics;
  final VoidCallback onToggleLyrics;

  const _TopBar({
    required this.song,
    required this.showLyrics,
    required this.onToggleLyrics,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // The bubble only carries synchronised lyrics, so the button only exists
    // for a track that has them.
    final synced = ref.watch(currentLyricsProvider).valueOrNull?.synced;
    final hasSynced = synced != null && synced.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down),
            tooltip: 'Réduire',
            onPressed: () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Text(
              'Lecture en cours',
              textAlign: TextAlign.center,
              style: textTheme.labelLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          // iOS : pas de fenêtre flottante par-dessus les autres applis.
          if (hasSynced && !Platform.isIOS && !isDesktop)
            const LyricsBubbleButton(),
          if (!isDesktop)
            IconButton(
              icon: const Icon(Icons.open_in_new),
              tooltip: 'Ouvrir dans Musicolet',
              onPressed: song == null ? null : () => _share(context, song!),
            ),
          IconButton(
            isSelected: showLyrics,
            icon: const Icon(Icons.lyrics_outlined),
            selectedIcon: const Icon(Icons.lyrics),
            tooltip: showLyrics
                ? 'Afficher la pochette'
                : 'Afficher les paroles',
            onPressed: song == null ? null : onToggleLyrics,
          ),
        ],
      ),
    );
  }
}

/// Sends the track to another app — Musicolet, above all.
///
/// The reason it is here rather than buried in a menu: the loop this app is
/// built around is write the lyrics, then check they show up somewhere else.
/// Making that a single tap from the now-playing screen is the difference
/// between checking your work and assuming it is fine.
Future<void> _share(BuildContext context, Song song) async {
  final messenger = ScaffoldMessenger.of(context);

  // Straight to Musicolet, no chooser.
  //
  // The sheet never listed it: a share needs the other app to declare a share
  // receiver, and a music player declares a handler for *opening* audio
  // instead. Naming the package uses that handler — and skips a chooser that
  // was, for this one purpose, only ever in the way.
  final outcome = await MediaStore.shareAudio(
    mediaStoreId: song.id,
    title: song.title,
    targetPackage: MediaStore.musicoletPackage,
  );

  switch (outcome) {
    case ShareOutcome.opened:
      return;
    case ShareOutcome.appNotInstalled:
      // Falls back to the sheet rather than dead-ending: without Musicolet the
      // user still has whatever else can open an audio file.
      messenger.showOnly(
        SnackBar(
          content: const Text("Musicolet n'est pas installé."),
          action: SnackBarAction(
            label: 'Autre app',
            onPressed: () =>
                MediaStore.shareAudio(mediaStoreId: song.id, title: song.title),
          ),
        ),
      );
    case ShareOutcome.failed:
      messenger.showOnly(
        const SnackBar(content: Text('Ouverture impossible pour ce morceau.')),
      );
  }
}

class ArtworkPane extends ConsumerWidget {
  final Song? song;

  /// Reveals the lyrics. Null only while there is no track to show any for.
  final VoidCallback? onTap;

  /// Swipe-down-to-minimise. The cover is the largest safe surface for it —
  /// nothing under it scrolls.
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;

  const ArtworkPane({
    super.key,
    required this.song,
    this.onTap,
    this.onVerticalDragUpdate,
    this.onVerticalDragEnd,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: GestureDetector(
          onTap: onTap,
          onLongPress: song == null
              ? null
              : () => _showArtworkMenu(context, ref),
          onSecondaryTap: song == null
              ? null
              : () => _showArtworkMenu(context, ref),
          onVerticalDragUpdate: onVerticalDragUpdate,
          onVerticalDragEnd: onVerticalDragEnd,
          child: AspectRatio(
            aspectRatio: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: scheme.shadow.withValues(alpha: 0.35),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: song == null
                    ? ColoredBox(color: scheme.surfaceContainerHighest)
                    // From the in-memory bytes cache, not a fresh
                    // MediaStore query per build: the query this replaces
                    // took ~300 ms, so opening the player showed the
                    // placeholder, then a blank, then the cover popping
                    // in. Playback warms the cache ahead of time.
                    : CachedArtwork(
                        cache:
                            ref.read(audioPlayerServiceProvider).artworkBytes,
                        song: song!,
                        fit: BoxFit.cover,
                        placeholder: ColoredBox(
                          color: scheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.music_note,
                            size: 96,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Long-press menu on the cover: view it full-screen or replace it
  /// directly, with the same Musicolet-style safe write as the tag editor
  /// (system permission, temp copy, atomic replace, rescan).
  void _showArtworkMenu(BuildContext context, WidgetRef ref) {
    final target = song;
    if (target == null) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.fullscreen),
              title: const Text('Voir en grand'),
              onTap: () {
                Navigator.pop(sheetContext);
                _viewFullscreen(
                  context,
                  ref.read(audioPlayerServiceProvider).artworkBytes,
                  target,
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit),
              title: const Text('Changer la pochette'),
              onTap: () {
                Navigator.pop(sheetContext);
                _changeCoverDirectly(context, ref, target);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Picks an image and writes it as the track's cover art, without opening
  /// the tag editor.
  Future<void> _changeCoverDirectly(
    BuildContext context,
    WidgetRef ref,
    Song target,
  ) async {
    final chosen = await FilePicker.pickFile(
      type: FileType.image,
      dialogTitle: 'Choisir une pochette',
    );
    final imagePath = chosen?.path;
    if (imagePath == null || !context.mounted) return;
    final bytes = await _readCoverBytes(imagePath);
    if (bytes == null || !context.mounted) return;

    // The cache copy, for the cleanup in the catch below.
    File? workCopy;
    try {
      // 1. System write permission (Android 11+). A refusal aborts silently.
      final granted = await MediaStore.requestWriteAccess(
        mediaStoreId: target.id,
        path: target.filePath,
      );
      if (!granted || !context.mounted) return;

      // 2. Work on a copy in the app's cache directory.
      final cacheDir = await getTemporaryDirectory();
      final workPath = p.join(cacheDir.path, 'cover_edit_${target.id}.tmp');
      final workFile = File(workPath);
      workCopy = workFile;
      if (await workFile.exists()) await workFile.delete();
      await File(target.filePath).copy(workPath);

      // 3. Artwork-only diff: every other field stays untouched.
      await Id3Writer.writeMetadata(workPath, (
        title: null,
        artist: null,
        album: null,
        albumArtist: null,
        genre: null,
        year: null,
        trackNumber: null,
        trackTotal: null,
        discNumber: null,
        discTotal: null,
        composer: null,
        comment: null,
        artwork: bytes,
      ));

      // 4. Binary copy over the original, via a sibling temp + atomic rename.
      //    Neither temp file outlives the call: the cache copy used to stay
      //    behind after every cover change, a whole audio file each time.
      final original = File(target.filePath);
      await AudioFileReplace.commit(workFile, original);

      // 5. Tell MediaStore the file changed, then drop the cached artwork.
      await MediaStore.rescan(original.path);
      if (!context.mounted) return;
      await ref.read(audioPlayerServiceProvider).forgetArtwork(target);
      // The list thumbnail and the player's tint come from the old cover too.
      ThumbnailCache.instance.evict(target.id);
      ref.invalidate(artworkSchemeProvider);
    } catch (_) {
      if (workCopy != null) await AudioFileReplace.deleteQuietly(workCopy);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showOnly(
        const SnackBar(content: Text('Changement de pochette impossible.')),
      );
      return;
    }

    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showOnly(const SnackBar(content: Text('Pochette mise à jour')));
  }

  Future<Uint8List?> _readCoverBytes(String imagePath) async {
    try {
      final bytes = await File(imagePath).readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  void _viewFullscreen(
    BuildContext context,
    ArtworkBytesCache cache,
    Song target,
  ) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: AspectRatio(
          aspectRatio: 1,
          child: CachedArtwork(
            cache: cache,
            song: target,
            fit: BoxFit.contain,
            placeholder: const Center(
              child: Icon(Icons.music_note, size: 96),
            ),
          ),
        ),
      ),
    );
  }
}

/// A song's full-size cover, drawn from the in-memory [ArtworkBytesCache].
///
/// Settled bytes render on the first frame — no placeholder flash when
/// the player opens. While a not-yet-cached cover loads, the previous
/// track's cover stays up (the old `keepOldArtwork` behaviour), or the
/// placeholder when there is nothing to keep.
class CachedArtwork extends StatefulWidget {
  const CachedArtwork({
    super.key,
    required this.cache,
    required this.song,
    required this.fit,
    required this.placeholder,
  });

  final ArtworkBytesCache cache;
  final Song song;
  final BoxFit fit;
  final Widget placeholder;

  @override
  State<CachedArtwork> createState() => _CachedArtworkState();
}

class _CachedArtworkState extends State<CachedArtwork> {
  /// What is on screen now: kept while the next track's cover loads, so
  /// the pane never blanks between tracks.
  Uint8List? _displayed;

  @override
  void initState() {
    super.initState();
    widget.cache.revision.addListener(_onCacheRevision);
    _syncWithCache();
  }

  @override
  void didUpdateWidget(CachedArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.cache, widget.cache)) {
      oldWidget.cache.revision.removeListener(_onCacheRevision);
      widget.cache.revision.addListener(_onCacheRevision);
    }
    if (oldWidget.song.id != widget.song.id) _syncWithCache();
  }

  @override
  void dispose() {
    widget.cache.revision.removeListener(_onCacheRevision);
    super.dispose();
  }

  /// A cover was forgotten (edited): if it is this one, fetch it again. The
  /// old picture stays up until the new one arrives.
  void _onCacheRevision() {
    if (!widget.cache.isResolved(widget.song)) _syncWithCache();
  }

  void _syncWithCache() {
    final cache = widget.cache;
    if (cache.isResolved(widget.song)) {
      final bytes = cache.peek(widget.song);
      _displayed = (bytes != null && bytes.isNotEmpty) ? bytes : null;
      return;
    }
    cache.load(widget.song).then((_) {
      if (mounted) setState(_syncWithCache);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _displayed;
    if (bytes == null) return widget.placeholder;
    return SizedBox.expand(
      child: Image.memory(
        bytes,
        fit: widget.fit,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
      ),
    );
  }
}

/// Karaoke pane. Empty and error states send the user to the online search
/// rather than leaving them on a blank screen (plan §3.2).
class LyricsPane extends ConsumerWidget {
  final Song? song;

  // No key: the AnimatedSwitcher keys the GestureDetector wrapping this pane,
  // since that is the child it actually swaps.
  const LyricsPane({
    super.key,
    required this.song,
    this.fontSize,
    this.coveredBelow = 0,
  });

  /// See [SyncedLyricsView.fontSize].
  final double? fontSize;

  /// See [SyncedLyricsView.coveredBelow].
  final double coveredBelow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final lyricsAsync = ref.watch(currentLyricsProvider);

    void searchOnline() {
      if (song == null) return;
      openSongScreen(
        context,
        ref,
        AppRoutes.lyricsSearch,
        SongRouteArgs(song: song!),
      );
    }

    return lyricsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      // A dead end used to be all there was: one grey sentence. The tag may
      // simply have been mid-write (another app, a batch), so a retry is
      // the first thing to offer; the online search is the way out when
      // the file's own lyrics are unreadable for good.
      error: (error, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: scheme.error),
              const SizedBox(height: 12),
              Text(
                'Les paroles de ce fichier n’ont pas pu être lues.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () => ref.invalidate(currentLyricsProvider),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Réessayer'),
                  ),
                  if (song != null)
                    TextButton.icon(
                      onPressed: searchOnline,
                      icon: const Icon(Icons.search, size: 18),
                      label: const Text('Chercher en ligne'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      data: (pair) {
        final synced = pair.synced;
        if (synced != null && synced.isNotEmpty) {
          return SyncedLyricsView(
            lyrics: synced,
            onSearchOnline: searchOnline,
            // A line is moved in the file, which does not have these.
            song: synced is GeneratedLyrics ? null : song,
            unsynced: pair.unsynced,
            fontSize: fontSize,
            coveredBelow: coveredBelow,
          );
        }

        // Plain lyrics still beat nothing — shown unscrolled, since there is
        // no timing to follow.
        final plain = pair.unsynced;
        if (plain != null && plain.isNotEmpty) {
          return _PlainLyrics(
            text: plain.text,
            onSearchOnline: searchOnline,
            fontSize: fontSize,
          );
        }

        // Nothing embedded at all — the empty state of SyncedLyricsView is the
        // "no lyrics, here's what you can do" screen.
        return SyncedLyricsView(
          lyrics: SyncedLyrics.empty(),
          onSearchOnline: searchOnline,
          song: song,
        );
      },
    );
  }
}

class _PlainLyrics extends ConsumerWidget {
  final String text;
  final VoidCallback onSearchOnline;

  final double? fontSize;

  const _PlainLyrics({
    required this.text,
    required this.onSearchOnline,
    this.fontSize,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final appearance = ref.watch(lyricsAppearanceProvider);
    final textAlign = switch (appearance.textAlign) {
      LyricsTextAlign.left => TextAlign.left,
      LyricsTextAlign.center => TextAlign.center,
      LyricsTextAlign.right => TextAlign.right,
    };
    var style = textTheme.bodyLarge!;
    if (appearance.fontStyle == LyricsFontStyle.stylized) {
      style = style.copyWith(fontFamily: serifFontFamily);
    }
    if (appearance.italic) {
      style = style.copyWith(fontStyle: FontStyle.italic);
    }
    style = style.copyWith(
      color: scheme.onSurface,
      // Untimed lines cannot follow the music: read as a page, a little
      // smaller than the line being sung would be.
      fontSize:
          (fontSize == null ? style.fontSize ?? 16 : fontSize! * 0.75) *
          appearance.fontScale,
      height: fontSize == null ? null : 1.55,
    );

    return Column(
      children: [
        Expanded(
          // Without the scrollbar a PC would draw beside them.
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text(
                ref.watch(shownTextProvider(text)),
                textAlign: textAlign,
                style: style,
              ),
            ),
          ),
        ),
        TextButton.icon(
          onPressed: onSearchOnline,
          icon: const Icon(Icons.search, size: 18),
          label: const Text('Chercher une version synchronisée'),
        ),
      ],
    );
  }
}

class _SongTitle extends StatelessWidget {
  final Song song;

  const _SongTitle({required this.song});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          // Scrolls when the name is longer than the screen, which for a
          // library built from downloads is most of the time — and an ellipsis
          // hides precisely the part that says which version this is.
          MarqueeText(
            text: song.title,
            style: textTheme.headlineSmall?.copyWith(
              color: scheme.onSurface,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            song.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Seek bar that commits once, on release — see the note in the sync editor's
/// copy: seeking per pixel makes the platform player stutter.
class PlayerSeekBar extends ConsumerStatefulWidget {
  final Song? song;

  /// The times on each side of the bar instead of under it (PC).
  final bool inline;

  const PlayerSeekBar({super.key, required this.song, this.inline = false});

  @override
  ConsumerState<PlayerSeekBar> createState() => _PlayerSeekBarState();
}

class _PlayerSeekBarState extends ConsumerState<PlayerSeekBar> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    // Rounded to ~100 ms: positionProvider ticks up to 60 Hz, and rebuilding
    // the slider that often is pure waste — a tenth of a second is invisible
    // on a seek bar.
    final position = ref.watch(
      positionProvider.select(
        (p) => Duration(
          milliseconds: (p.valueOrNull?.inMilliseconds ?? 0) ~/ 100 * 100,
        ),
      ),
    );
    final duration =
        ref.watch(durationProvider).valueOrNull ??
        widget.song?.durationValue ??
        Duration.zero;

    final max = duration.inMilliseconds.toDouble();
    final value = (_dragValue ?? position.inMilliseconds.toDouble()).clamp(
      0.0,
      max,
    );

    final labelStyle = textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final slider = Semantics(
            label: 'Position de lecture',
            child: Slider(
              value: value,
              // TalkBack read a bare percentage (« 47 % »): the time, as
              // the labels under the bar show it.
              semanticFormatterCallback: (v) =>
                  '${formatClock(Duration(milliseconds: v.toInt()))} '
                  'sur ${formatClock(duration)}',
              // A zero max would make Slider throw before the duration
              // arrives.
              max: max <= 0 ? 1 : max,
              onChanged: max <= 0
                  ? null
                  : (v) => setState(() => _dragValue = v),
              onChangeEnd: (v) {
                final service = ref.read(audioPlayerServiceProvider);
                unawaited(
                  PlayerControls.run(
                    () => service.seekTo(Duration(milliseconds: v.toInt())),
                  ),
                );
                setState(() => _dragValue = null);
              },
            ),
          );
    final elapsed = Text(
      formatClock(Duration(milliseconds: value.toInt())),
      style: labelStyle,
    );
    final total = Text(formatClock(duration), style: labelStyle);
    if (widget.inline) {
      return Row(
        children: [
          SizedBox(width: 44, child: Align(
            alignment: Alignment.centerRight,
            child: elapsed,
          )),
          Expanded(child: SizedBox(height: 28, child: slider)),
          SizedBox(width: 44, child: total),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          slider,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                elapsed,
                total,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The row of secondary actions under the transport controls — in the
/// thumb's reach, one tap each, 48 dp minimum.
///
/// Three buttons, by how often they are wanted while listening:
///  * Paroles: the lyrics tools (search online, timing, text) and the tag
///    editor, as one sheet — the toggle between cover and lyrics stays in
///    the top bar, where it always was;
///  * Favori: the ♥, one tap;
///  * Plus: the rest — the queue, the sleep timer, the saved queues and the
///    « wrong lyrics » mark. A dot on it while the sleep timer runs.
class _PlayerActions extends ConsumerWidget {
  final Song? song;
  final VoidCallback onOpenQueue;

  const _PlayerActions({required this.song, required this.onOpenQueue});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timerActive = ref.watch(
      sleepTimerProvider.select((t) => t.active),
    );
    final target = song;
    final isFavorite =
        target != null && ref.watch(favoritesProvider).contains(target.filePath);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          _ActionButton(
            icon: Icons.lyrics_outlined,
            label: 'Paroles',
            tooltip: 'Outils des paroles et tags',
            onPressed: target == null
                ? null
                : () => _openLyricsTools(context, target),
          ),
          _ActionButton(
            icon: Icons.favorite_border,
            selectedIcon: Icons.favorite,
            label: 'Favori',
            tooltip: isFavorite ? 'Retirer des favoris' : 'Ajouter aux favoris',
            selected: isFavorite,
            onPressed: target == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    unawaited(
                      ref.read(favoritesProvider.notifier).toggle(target),
                    );
                  },
          ),
          _ActionButton(
            icon: Icons.more_horiz,
            label: 'Plus',
            tooltip: timerActive
                ? 'Plus d’actions — minuteur en cours'
                : 'Plus d’actions',
            badge: timerActive,
            onPressed: () => _openMoreSheet(context, ref),
          ),
        ],
      ),
    );
  }

  /// The lyrics tools and the tag editor: the sheet the « Paroles » button
  /// of the bottom row always opened.
  void _openLyricsTools(BuildContext context, Song target) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        void go(String route, SongRouteArgs args) {
          Navigator.pop(sheetContext);
          Navigator.pushNamed(context, route, arguments: args);
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.travel_explore),
                  title: const Text('Rechercher des paroles en ligne'),
                  subtitle: const Text('Paroles calées et texte via LRCLIB'),
                  onTap: () => go(
                    AppRoutes.lyricsSearch,
                    SongRouteArgs(song: target),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.schedule),
                  title: const Text('Ajuster la synchronisation'),
                  subtitle: const Text('Caler chaque ligne sur la lecture'),
                  onTap: () => go(
                    AppRoutes.syncEditor,
                    SongRouteArgs(song: target, editorMode: SyncMode.synced),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.edit_note),
                  title: const Text('Éditer le texte des paroles'),
                  subtitle: const Text('Saisie ou collage manuel'),
                  // The same screen, opened on its plain-text half (T4).
                  onTap: () => go(
                    AppRoutes.syncEditor,
                    SongRouteArgs(song: target, editorMode: SyncMode.simple),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.edit),
                  title: const Text('Modifier les tags'),
                  subtitle: const Text('Titre, artiste, album, pochette…'),
                  onTap: () => go(
                    AppRoutes.tagEditor,
                    SongRouteArgs(song: target),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Everything else: the queue, the sleep timer, the saved queues and the
  /// « wrong lyrics » mark.
  void _openMoreSheet(BuildContext context, WidgetRef ref) {
    final target = song;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        void go(VoidCallback action) {
          Navigator.pop(sheetContext);
          action();
        }

        return SafeArea(
          child: SingleChildScrollView(
            // The sheet's own context dies with the sheet: every action below
            // runs on the screen's `context` and `ref`, after the pop.
            child: Consumer(
              builder: (_, sheetRef, _) {
                final timer = sheetRef.watch(sleepTimerProvider);
                final remaining = timer.remaining;
                final timerSubtitle = !timer.active
                    ? 'Arrêter la lecture plus tard'
                    : remaining != null
                    ? 'Arrêt dans ${remaining.inMinutes} min'
                    : 'Arrêt à la fin du morceau';
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.queue_music),
                      title: const Text('File d’attente'),
                      onTap: () => go(onOpenQueue),
                    ),
                    ListTile(
                      leading: Icon(
                        timer.active ? Icons.timer : Icons.timer_outlined,
                      ),
                      title: const Text('Minuteur d’arrêt'),
                      subtitle: Text(timerSubtitle),
                      onTap: () => go(() => showSleepTimerSheet(context)),
                    ),
                    if (!isDesktop)
                      ListTile(
                        leading: const Icon(Icons.nightlight_outlined),
                        title: const Text('Veille paroles'),
                        onTap: () =>
                            go(() => unawaited(openLockLyrics(context))),
                      ),
                    ListTile(
                      leading: const Icon(Icons.playlist_play),
                      title: const Text('Files d’attente enregistrées'),
                      onTap: () => go(() => showQueuesSheet(context)),
                    ),
                    if (target != null)
                      ListTile(
                        leading: const Icon(Icons.block),
                        title: const Text('Paroles incorrectes'),
                        subtitle: const Text(
                          'Supprimer ces paroles et ne plus en télécharger',
                        ),
                        onTap: () => go(
                          () => unawaited(
                            markLyricsMismatch(context, ref, target),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// One button of [_PlayerActions]: icon over a short label, the whole cell
/// tappable, at least 48 × 48 dp.
class _ActionButton extends StatelessWidget {
  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final String tooltip;
  final bool selected;

  /// A small dot on the icon: something runs behind this button (the
  /// sleep timer, behind « Plus »).
  final bool badge;
  final VoidCallback? onPressed;

  const _ActionButton({
    required this.icon,
    this.selectedIcon,
    required this.label,
    required this.tooltip,
    this.selected = false,
    this.badge = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final enabled = onPressed != null;
    final color = !enabled
        ? scheme.onSurface.withValues(alpha: 0.38)
        : selected
        ? scheme.onSecondaryContainer
        : scheme.onSurfaceVariant;

    return Expanded(
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          selected: selected,
          enabled: enabled,
          label: tooltip,
          excludeSemantics: true,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // The M3 navigation-bar idiom: a pill behind the icon marks
                  // the « on » state (lyrics shown, timer running).
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    width: 56,
                    height: 30,
                    decoration: BoxDecoration(
                      color: selected
                          ? scheme.secondaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: Badge(
                        key: ValueKey<bool>(selected),
                        isLabelVisible: badge,
                        smallSize: 8,
                        child: Icon(
                          selected ? (selectedIcon ?? icon) : icon,
                          size: 22,
                          color: color,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(color: color),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// « Paroles incorrectes » (menu de « Lecture en cours »).
///
/// Supprime les paroles du morceau en cours — celles qui ne lui
/// correspondent pas — puis le marque « non correspondant » : plus
/// aucun téléchargement automatique pour lui, jusqu'à ce que ses
/// vraies paroles soient trouvées. Coller, chercher ou éditer
/// manuellement restent possibles et effacent la marque.
///
/// Si le morceau est déjà marqué, retire juste la marque (sans rien
/// retélécharger). L'annulation de la suppression restaure les
/// paroles ET retire la marque.
Future<void> markLyricsMismatch(
  BuildContext context,
  WidgetRef ref,
  Song song,
) async {
  final mismatch = ref.read(lyricsMismatchStoreProvider);
  final repository = ref.read(lyricsRepositoryProvider);
  final backups = ref.read(tagBackupStoreProvider);
  final changes = ref.read(tagChangeProvider);
  final messenger = ScaffoldMessenger.of(context);

  // Déjà marqué : retirer la marque, sans rien retélécharger.
  if (await mismatch.isMismatched(
    song.filePath,
    title: song.title,
    artist: song.artist,
  )) {
    await mismatch.unmark(song.filePath);
    await mismatch.save();
    messenger.showOnly(
      const SnackBar(
        content: Text(
          'Marque « non correspondant » retirée : les téléchargements automatiques reprendront pour ce morceau.',
        ),
      ),
    );
    return;
  }

  // Paroles actuelles, lues depuis le fichier : le cache de statut
  // ne suffit pas pour décider d'une suppression. Illisible = on agit
  // comme s'il n'y avait rien — la marque bloque alors les
  // téléchargements qui échoueraient de toute façon.
  LyricsPair current;
  try {
    current = await repository.readLyrics(song.filePath);
  } catch (_) {
    current = (synced: null, unsynced: null);
  }
  final hasAny =
      (current.synced != null && current.synced!.isNotEmpty) ||
      (current.unsynced != null && current.unsynced!.text.trim().isNotEmpty);

  var canUndo = false;
  var sidecarKept = false;
  if (hasAny) {
    if (!await PermissionService.hasWriteAccess()) {
      messenger.showOnly(
        const SnackBar(
          content: Text(
            'Écriture impossible : l’accès aux fichiers n’est pas accordé. Paroles gardées, morceau non marqué.',
          ),
        ),
      );
      return;
    }
    canUndo = await backups.capture(song.filePath);
    try {
      // Suppression : écrire sans paroles. `embedLyrics` n'efface
      // jamais la marque sur suppression — c'est l'ordre (supprimer
      // puis marquer) qui fait tenir l'ensemble.
      await repository.embedLyrics(song.filePath);
    } catch (e) {
      // Torn in place: keep the backup (it is in the tag history), and
      // say so instead of « nothing happened ».
      final torn = canUndo && writeMayHaveChangedFile(e);
      if (torn) {
        await backups.markWritten(song.filePath);
      } else if (canUndo) {
        await backups.discardLatest(song.filePath);
      }
      messenger.showOnly(
        SnackBar(
          content: Text(
            torn
                ? 'Suppression interrompue : le fichier a pu changer. '
                      'L’état précédent reste restaurable.'
                : 'Suppression impossible : $e',
          ),
        ),
      );
      return;
    }
    // Le sidecar .lrc (Musicolet) survit à l'effacement du fichier
    // audio, et l'écran le relit en repli : sans ça, les paroles
    // reviennent à la lecture suivante. Il est sauvegardé par
    // `capture`, donc « Annuler » le restaure avec le tag.
    try {
      await backups.deleteSidecar(song.filePath);
    } on FileSystemException {
      sidecarKept = true;
    }
    if (canUndo) await backups.markWritten(song.filePath);
    changes.fileChanged(song.filePath);
  }

  await mismatch.markMismatched(
    song.filePath,
    title: song.title,
    artist: song.artist,
  );
  await mismatch.save();
  messenger.showOnly(
    SnackBar(
      content: Text(
        sidecarKept
            ? 'Paroles supprimées du fichier et morceau marqué, mais le .lrc à côté n’a pas pu être supprimé : elles peuvent revenir.'
            : hasAny
                ? 'Paroles supprimées. Morceau marqué « non correspondant » : plus de téléchargement automatique.'
                : 'Morceau marqué « non correspondant » : plus de téléchargement automatique.',
      ),
      duration: const Duration(seconds: 6),
      action: hasAny && canUndo
          ? SnackBarAction(
              label: 'Annuler',
              onPressed: () async {
                final failure = await changes.undo(song.filePath);
                await mismatch.unmark(song.filePath);
                await mismatch.save();
                messenger.showOnly(
                  SnackBar(
                    content: Text(
                      failure ??
                          'Paroles précédentes rétablies, marque retirée.',
                    ),
                  ),
                );
              },
            )
          : null,
    ),
  );
}
