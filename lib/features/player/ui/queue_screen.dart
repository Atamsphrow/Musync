import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

/// The route for the player's live queue, as pushed by the ⋮ menu's
/// « File d'attente » entry: the ≡ handle moves a track (drag up/down)
/// or removes it (drag right), tap one to play it.
///
/// The page lives to the RIGHT of the player: it slides in from the
/// right, and a rightward swipe on the list takes it back — the page
/// follows the finger, the player reappears underneath (the route is
/// not opaque), and releasing far enough slides it the rest of the way
/// out before popping. The in-player panel is a different geometry
/// (it sits on the left) and keeps its leftward close.
Route<void> queueScreenRoute() {
  return PageRouteBuilder<void>(
    opaque: false,
    pageBuilder: (context, animation, secondaryAnimation) =>
        const QueueScreen(),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final offset = animation.drive(
        Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
      );
      // RepaintBoundary, like the player route: the page glides as an
      // already-rasterised texture instead of repainting with the slide.
      return SlideTransition(
        position: offset,
        child: RepaintBoundary(child: child),
      );
    },
    transitionDuration: const Duration(milliseconds: 300),
    reverseTransitionDuration: const Duration(milliseconds: 250),
  );
}

class QueueScreen extends StatefulWidget {
  const QueueScreen({super.key});

  @override
  State<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<QueueScreen>
    with SingleTickerProviderStateMixin {
  /// How far the page is dragged right by the return swipe.
  ///
  /// A notifier, NOT a double + setState: the drag reports an event per
  /// pointer move and the settle an update per frame, and a setState
  /// here rebuilt the whole screen — Scaffold, list, every visible
  /// row — for what is only a horizontal translation. The
  /// ValueListenableBuilder in [build] now moves just the Transform.
  final ValueNotifier<double> _dragOffset = ValueNotifier<double>(0);

  /// Drives the page out (on a committed return swipe) or back to rest.
  late final AnimationController _settleAnim;
  double _settleFrom = 0;
  double _settleTarget = 0;
  bool _settlePops = false;

  @override
  void initState() {
    super.initState();
    _settleAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    _settleAnim.addListener(() {
      _dragOffset.value = _settleFrom +
          (_settleTarget - _settleFrom) *
              Curves.easeOutCubic.transform(_settleAnim.value);
    });
    _settleAnim.addStatusListener((status) {
      if (status != AnimationStatus.completed || !_settlePops) return;
      _settlePops = false;
      Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    _settleAnim.dispose();
    _dragOffset.dispose();
    super.dispose();
  }

  void _onReturnDragStart() => _settleAnim.stop();

  void _onReturnDragUpdate(double dx, double dy) {
    // Rightward only: the page follows the finger out; a leftward drag
    // on the list does nothing here.
    if (dx <= 0) return;
    _dragOffset.value = dx;
  }

  void _onReturnDragEnd(double dx, double velocityX) {
    final width = MediaQuery.sizeOf(context).width;
    final commit = dx >= 90 || velocityX >= 500;
    _settleFrom = _dragOffset.value;
    _settleTarget = commit ? width : 0;
    _settlePops = commit;
    _settleAnim.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Built once per build and handed to the ValueListenableBuilder as
    // its child: a drag tick rebuilds only the Transform, never this
    // Scaffold or the list inside it.
    final page = Scaffold(
      appBar: AppBar(
        title: const QueueSummaryTitle(),
      ),
      backgroundColor: scheme.surface,
      body: SafeArea(
        top: false,
        child: _AfterTransition(
          child: QueueListBody(
            onDragSwipeStart: _onReturnDragStart,
            onDragSwipeUpdate: _onReturnDragUpdate,
            onDragSwipeEnd: _onReturnDragEnd,
          ),
        ),
      ),
    );
    return ValueListenableBuilder<double>(
      valueListenable: _dragOffset,
      child: page,
      builder: (context, dx, child) =>
          Transform.translate(offset: Offset(dx, 0), child: child),
    );
  }
}

/// Shows [child] only once the route's entrance transition completes:
/// the queue list is this screen's heavy part, and building it during
/// the slide-in paid its layout on the very frames that should only
/// have been moving the page — the same disease the player screen's
/// lazy panel cured. The page enters with its title bar and an empty
/// body for ~300 ms, then the list appears.
class _AfterTransition extends StatefulWidget {
  const _AfterTransition({required this.child});

  final Widget child;

  @override
  State<_AfterTransition> createState() => _AfterTransitionState();
}

class _AfterTransitionState extends State<_AfterTransition> {
  bool _ready = false;
  Animation<double>? _animation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready || _animation != null) return;
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.status == AnimationStatus.completed) {
      _ready = true;
      return;
    }
    _animation = animation..addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _ready = true);
    }
  }

  @override
  void dispose() {
    _animation?.removeStatusListener(_onStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.child : const SizedBox.expand();
}

/// The queue content itself, without the Scaffold: shared by the [QueueScreen]
/// route and the now-playing screen's swipe-in panel.
class QueueListBody extends ConsumerStatefulWidget {
  /// Balayage horizontal sur la liste, rapporté à l'hôte : la liste
  /// elle-même ne navigue pas et ne déplace rien.
  ///
  /// Le geste n'est rapporté qu'une fois franchement horizontal (voir le
  /// suivi dans le State) : [onDragSwipeStart] au début, [onDragSwipeUpdate]
  /// avec le déplacement cumulé pendant le geste, [onDragSwipeEnd] avec le
  /// déplacement total et la vélocité horizontale au relâcher. Le panneau
  /// coulissant suit le doigt avec (comme le balayage aller), l'écran de
  /// file se contente de dépiler sa route à la fin.
  final VoidCallback? onDragSwipeStart;
  final void Function(double dx, double dy)? onDragSwipeUpdate;
  final void Function(double dx, double velocityX)? onDragSwipeEnd;

  const QueueListBody({
    super.key,
    this.onDragSwipeStart,
    this.onDragSwipeUpdate,
    this.onDragSwipeEnd,
  });

  @override
  ConsumerState<QueueListBody> createState() => _QueueListBodyState();
}

class _QueueListBodyState extends ConsumerState<QueueListBody>
    with SingleTickerProviderStateMixin {
  /// Row height before the first row has been measured.
  static const double _fallbackRowExtent = 72;

  /// The rows' real height, measured on a built row (see [_RowExtentProbe]).
  ///
  /// A two-line ListTile is nominally 72 dp, but text scaling and theme
  /// metrics move it — and every computation below multiplies the error by
  /// the track's index: a 4 dp miss lands the « aller au morceau en cours »
  /// jump four rows short at index 70, and wrongly shows or hides the
  /// button. Measuring removes the guess entirely.
  double _rowExtent = _fallbackRowExtent;
  bool _extentMeasured = false;

  void _reportRowExtent(double extent) {
    if (_reorderActive) return;
    if (extent <= 0 || (extent - _rowExtent).abs() < 0.5) return;
    _rowExtent = extent;
    if (!_extentMeasured) {
      _extentMeasured = true;
      // First real measurement: the open-on-current jump in initState ran
      // on the fallback estimate — redo it with the true row height.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToCurrent(animated: false),
      );
    }
    _updateLocateButton();
  }

  final ScrollController _scrollController = ScrollController();

  /// True while a reorder drag is in flight. Extent reports are ignored
  /// then: the drag proxy is a second build of a row, and letting its
  /// (possibly distorted) measure feed back into [_rowExtent] mid-drag
  /// would rebuild the list under the user's finger.
  bool _reorderActive = false;

  /// The row being moved, and the list state moving it — see [_dropNow].
  int? _reorderFrom;
  SliverReorderableListState? _reorderSliver;

  /// Whether the « aller au morceau en cours » button shows: the current
  /// track is estimated outside the visible window.
  bool _showLocateButton = false;

  /// Ends the remove slide-out/slide-back animation.
  late final AnimationController _removeAnim;

  @override
  void initState() {
    super.initState();
    _removeAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    _removeAnim.addListener(() {
      if (_removeSong == null) return;
      setState(() {
        _removeDx = _removeAnimFrom +
            (_removeAnimTarget - _removeAnimFrom) *
                Curves.easeOutCubic.transform(_removeAnim.value);
      });
    });
    _removeAnim.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      final song = _removeAnimSong;
      _removeAnimSong = null;
      _removeHold?.cancel();
      _removeHold = null;
      _removeSong = null;
      _removeDx = 0;
      if (mounted) setState(() {});
      if (_removeCommit && song != null) unawaited(_executeRemove(song));
    });
    _scrollController.addListener(_updateLocateButton);
    // Open on the current track: with a queue of thousands of songs,
    // landing at the top and hunting by hand is not a way in. A jump, not
    // an animation — the distance can be enormous.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToCurrent(animated: false),
    );
  }

  // ── Balayage horizontal sur la liste, rapporté à l'hôte ──
  //
  // Observed through a Listener, outside the gesture arena: the ≡
  // handle's drag listener owns the gestures that start on a row, so a
  // GestureDetector here would never win a leftward drag. The host is
  // only called once the drag is unmistakably horizontal — engaging
  // earlier would make the slide panel wobble along with every vertical
  // scroll of the list.
  int? _trackedPointer;
  double _swipeDx = 0;
  double _swipeDy = 0;
  bool _swipeEngaged = false;

  /// Displacement at engagement: updates are reported relative to it, so
  /// the host's follow starts at zero instead of jumping by the ~24 px
  /// the drag needed to prove itself horizontal. The end callback still
  /// gets the total displacement.
  double _engagedDx = 0;
  double _engagedDy = 0;
  VelocityTracker? _velocityTracker;

  /// Scroll offset when the tracked finger went down. A horizontal
  /// swipe must not scroll the list — not even the few pixels of
  /// vertical drift before the swipe proves itself — so at engagement
  /// the offset is restored to this and the scroll is held until the
  /// finger lifts (Musicolet behaves the same way).
  double _swipeStartPixels = 0;
  ScrollHoldController? _swipeHold;
  bool _swipeHoldActive = false;

  void _onPointerDown(PointerDownEvent event) {
    if (_trackedPointer != null) return;
    _trackedPointer = event.pointer;
    _swipeDx = 0;
    _swipeDy = 0;
    _swipeEngaged = false;
    _swipeStartPixels =
        _scrollController.hasClients ? _scrollController.position.pixels : 0;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _trackedPointer) return;
    // A gesture that starts on the ≡ handle belongs to the handle
    // (reorder or remove); it never drives the host's swipe.
    if (event.pointer == _handlePointer) return;
    _swipeDx += event.delta.dx;
    _swipeDy += event.delta.dy;
    _velocityTracker?.addPosition(event.timeStamp, event.position);
    if (!_swipeEngaged) {
      if (_swipeDx.abs() < 24 ||
          _swipeDx.abs() < 1.5 * _swipeDy.abs()) {
        return;
      }
      _swipeEngaged = true;
      _engagedDx = _swipeDx;
      _engagedDy = _swipeDy;
      _freezeScrollForSwipe();
      widget.onDragSwipeStart?.call();
    }
    widget.onDragSwipeUpdate?.call(
      _swipeDx - _engagedDx,
      _swipeDy - _engagedDy,
    );
  }

  /// Holds the list's scroll for the rest of the swipe and undoes the
  /// vertical drift accumulated before engagement.
  void _freezeScrollForSwipe() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    _swipeHold = position.hold(() {});
    if (position.pixels != _swipeStartPixels) {
      // The jump replaces the held activity — the hold is spent, and
      // cancelling its controller afterwards would touch a disposed
      // activity.
      position.jumpTo(_swipeStartPixels);
      _swipeHold = null;
      _swipeHoldActive = false;
    } else {
      _swipeHoldActive = true;
    }
  }

  void _releaseSwipeHold() {
    if (_swipeHoldActive) _swipeHold?.cancel();
    _swipeHold = null;
    _swipeHoldActive = false;
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _trackedPointer) return;
    _trackedPointer = null;
    if (!_swipeEngaged) return;
    _swipeEngaged = false;
    _releaseSwipeHold();
    final velocity =
        _velocityTracker?.getVelocity().pixelsPerSecond.dx ?? 0;
    widget.onDragSwipeEnd?.call(_swipeDx, velocity);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _trackedPointer) return;
    _trackedPointer = null;
    if (!_swipeEngaged) return;
    _swipeEngaged = false;
    _releaseSwipeHold();
    // Settle whatever the drag was driving, as if released still.
    widget.onDragSwipeEnd?.call(_swipeDx, 0);
  }

  // ── Poignée ≡ : la direction décide, comme Musicolet ──
  //
  // Au pointer-down, le reorder du framework entre dans l'arène avec
  // [_HandleReorderRecognizer] (comme ReorderableDragStartListener) — puis
  // les premiers pixels disent où va le geste, et le reconnaisseur attend
  // cette décision au lieu de trancher seul :
  //   • vers le haut ou le bas : ce reorder l'emporte sur le défilement
  //     de la liste, inscrit lui aussi dès l'appui ; démarré plus tard,
  //     il arrivait souvent après lui et la liste défilait à la place ;
  //   • franchement à droite : la ligne elle-même suit le doigt,
  //     rigidement, pendant que le défilement de la liste est tenu —
  //     au relâcher, passé le seuil elle finit de sortir et elle est
  //     retirée ; en dessous, elle revient à sa place. Le reconnaisseur
  //     prend alors l'arène sans lancer de reorder : un arc naturel du
  //     doigt (150 px à droite, 25 px vers le bas) ne soulève plus la
  //     ligne en plein retrait, et la liste ne défile pas non plus.
  static const double _handleDecisionSlop = 12;
  static const double _removeThreshold = 120;

  int? _handlePointer;
  Song? _handleSong;
  _HandleReorderRecognizer? _handleRecognizer;
  double _handleDx = 0;
  double _handleDy = 0;
  bool _handleDecided = false;
  bool _handleReorder = false;

  /// The song being dragged right out, and its live X offset. The row
  /// is rendered translated by this much (see the item builder).
  Song? _removeSong;
  double _removeDx = 0;
  ScrollHoldController? _removeHold;
  double _removeAnimFrom = 0;
  double _removeAnimTarget = 0;
  bool _removeCommit = false;
  Song? _removeAnimSong;

  void _handleDragStart(
    PointerDownEvent event,
    Song song,
    int index,
    BuildContext handleContext,
  ) {
    if (_handlePointer != null || _removeAnim.isAnimating) return;
    _handlePointer = event.pointer;
    _handleSong = song;
    _handleDx = 0;
    _handleDy = 0;
    _handleDecided = false;
    _handleReorder = false;
    _handleRecognizer = null;

    // The reorder joins the gesture arena NOW, on the down event — as
    // Flutter's own ReorderableDragStartListener does. It used to be
    // started later, once the drag had been judged vertical: by then the
    // list's own scroll recognizer, in the arena since the down, had often
    // won, and dragging the handle up or down scrolled the queue instead of
    // moving the track. It waits for [_handleDragMove]'s direction call,
    // so a drag to the right is left to the remove gesture below.
    final sliver = SliverReorderableList.maybeOf(handleContext);
    if (sliver == null) return;
    _reorderSliver = sliver;
    // The device's own touch slop (often 8 dp, not Flutter's default 18):
    // without it the list's scroll, which does use it, always claimed the
    // finger first and the handle could not move a track at all.
    final recognizer = _HandleReorderRecognizer(debugOwner: this)
      ..gestureSettings = MediaQuery.maybeGestureSettingsOf(handleContext);
    _handleRecognizer = recognizer;
    try {
      sliver.startItemDragReorder(
        index: index,
        event: event,
        recognizer: recognizer,
      );
    } catch (e) {
      DebugLog.instance.warning(
        'QueueScreen',
        'Reorder start failed on the handle',
        error: e,
      );
    }
  }

  void _handleDragMove(PointerMoveEvent event) {
    if (event.pointer != _handlePointer) return;
    _handleDx += event.delta.dx;
    _handleDy += event.delta.dy;
    if (_handleReorder) return; // The framework owns the gesture now.
    if (_removeSong != null) {
      // Remove drag: the row follows the finger right, never back past
      // its slot.
      setState(() => _removeDx = _handleDx.clamp(0.0, double.infinity));
      return;
    }
    if (_handleDecided) return;
    final adx = _handleDx.abs();
    final ady = _handleDy.abs();
    if (adx < _handleDecisionSlop && ady < _handleDecisionSlop) return;
    _handleDecided = true;
    // Told before the recognizer sees this same move: listeners run ahead
    // of the gesture arena's pointer routes.
    _handleRecognizer?.reorder = ady >= adx;
    if (ady >= adx) {
      // Vertical: the reorder recognizer registered on the down event owns
      // it (the sliver state disposes it at the end of the drag).
      _handleReorder = true;
    } else if (_handleDx > 0) {
      // Right: remove drag. Hold the list's scroll — the finger may
      // drift vertically, the list must not follow.
      final song = _handleSong;
      if (song == null) return;
      if (_scrollController.hasClients) {
        _removeHold = _scrollController.position.hold(() {});
      }
      setState(() {
        _removeSong = song;
        _removeDx = _handleDx;
      });
    }
    // Left from the handle: nothing of ours — the gesture just dies.
  }

  void _handleDragEnd(PointerUpEvent event) {
    if (event.pointer != _handlePointer) return;
    _handlePointer = null;
    _handleSong = null;
    _handleRecognizer = null; // The sliver disposes it.
    if (_removeSong != null) {
      _finishRemoveDrag(commit: _removeDx >= _removeThreshold);
    }
  }

  void _handleDragCancel(PointerCancelEvent event) {
    if (event.pointer != _handlePointer) return;
    _handlePointer = null;
    _handleSong = null;
    _handleRecognizer = null;
    if (_removeSong != null) _finishRemoveDrag(commit: false);
  }

  /// Ends a remove drag: past the threshold the row slides the rest of
  /// the way out and is removed when the slide completes; below it, it
  /// slides back to its slot. The removal itself runs from the
  /// animation's completion listener (see initState).
  void _finishRemoveDrag({required bool commit}) {
    if (_removeSong == null) return;
    _removeCommit = commit;
    _removeAnimSong = _removeSong;
    _removeAnimFrom = _removeDx;
    _removeAnimTarget = commit ? MediaQuery.sizeOf(context).width : 0;
    _removeAnim.forward(from: 0);
  }

  /// Retire [song] où qu'il soit rendu dans la file — le drag qui a
  /// déclenché le retrait peut aussi l'avoir réordonné entre-temps,
  /// donc jamais d'index capturé à l'avance. `identical` distingue deux
  /// occurrences du même morceau.
  Future<void> _executeRemove(Song song) async {
    final queue = ref.read(audioPlayerServiceProvider).queue;
    final index = queue.indexWhere((s) => identical(s, song));
    if (index < 0) return;
    await _remove(index, song);
  }

  @override
  void dispose() {
    _removeAnim.dispose();
    _swipeHold?.cancel();
    _removeHold?.cancel();
    _scrollController.removeListener(_updateLocateButton);
    _scrollController.dispose();
    super.dispose();
  }

  void _updateLocateButton() {
    if (!mounted || !_scrollController.hasClients) return;
    final service = ref.read(audioPlayerServiceProvider);
    final index = service.currentIndex;
    final show = index >= 0 &&
        index < service.queue.length &&
        _currentOutsideView(index);
    if (show != _showLocateButton) {
      setState(() => _showLocateButton = show);
    }
  }

  bool _currentOutsideView(int index) {
    final position = _scrollController.position;
    final top = index * _rowExtent;
    final bottom = top + _rowExtent;
    return bottom < position.pixels ||
        top > position.pixels + position.viewportDimension;
  }

  /// Brings the current track into view, centred when possible.
  ///
  /// Pure offset math, exact because the row height is measured rather
  /// than guessed. There is deliberately no `ensureVisible` step: it
  /// needed a GlobalKey on the current row, and a GlobalKey inside a
  /// reorderable row corrupts the drag — the proxy builds a second copy
  /// of the subtree, the key's element is stolen by the proxy, and the
  /// dragged copy of the playing track renders at a wrong height,
  /// overlapping its neighbours.
  Future<void> _scrollToCurrent({bool animated = true}) async {
    if (!mounted || !_scrollController.hasClients) return;
    final service = ref.read(audioPlayerServiceProvider);
    final index = service.currentIndex;
    if (index < 0 || index >= service.queue.length) return;
    final position = _scrollController.position;
    final target = (index * _rowExtent -
            position.viewportDimension / 2 +
            _rowExtent / 2)
        .clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - target).abs() > _rowExtent) {
      if (animated) {
        await _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    }
    _updateLocateButton();
  }

  /// F6 hook: mirrors the player's queue into the active named queue, so the
  /// named queue stays an exact snapshot after a reorder/remove/play-next.
  ///
  /// Best-effort: the queue mutation itself already succeeded. The `mounted`
  /// guard matters because the callers run after an await — by then this
  /// widget may be disposed, and using `ref` then throws (and would be
  /// swallowed by the catch below, skipping the sync silently).
  Future<void> _syncActiveQueue() async {
    if (!mounted) return;
    try {
      await ref.read(namedQueuesProvider.notifier).syncActiveFromPlayer();
    } catch (_) {
      // Best-effort: the queue mutation itself already succeeded.
    }
  }

  /// The finger lifted: the row takes its new place on the very next frame.
  ///
  /// Flutter's list first plays a 250 ms animation and only then reports the
  /// move, so the track seemed to hesitate before settling. Applying the
  /// order and ending the drag ourselves skips that wait. In a microtask: we
  /// are called from inside the drag that [cancelReorder] disposes.
  void _dropNow(int gapIndex) {
    _reorderActive = false;
    final from = _reorderFrom;
    final sliver = _reorderSliver;
    _reorderFrom = null;
    if (from == null || sliver == null) return;
    scheduleMicrotask(() {
      if (!mounted || !sliver.mounted) return;
      sliver.cancelReorder();
      // The gap is counted with the row still in its old slot.
      final to = gapIndex > from ? gapIndex - 1 : gapIndex;
      if (to != from) _reorder(from, to);
    });
  }

  void _reorder(int oldIndex, int newIndex) {
    // Synchronous: the sliver animates the displaced rows from the
    // next frame, so the new order must be applied before returning —
    // awaiting the player mirror first is what made the rows jump instead
    // of sliding. The mirror and the named-queue sync follow in the
    // background.
    final moved = ref
        .read(audioPlayerServiceProvider)
        .reorderQueueSync(oldIndex, newIndex);
    if (mounted) setState(() {});
    if (moved == null) return;
    unawaited(_applyReorder(moved.$1, moved.$2));
  }

  Future<void> _applyReorder(int oldIndex, int newIndex) async {
    await ref
        .read(audioPlayerServiceProvider)
        .reorderQueueApply(oldIndex, newIndex);
    await _syncActiveQueue();
    if (mounted) setState(() {});
  }

  Future<void> _remove(int index, Song song) async {
    try {
      await ref.read(audioPlayerServiceProvider).removeFromQueue(index);
    } catch (error) {
      // Runs from an animation listener via unawaited: an error here had
      // nowhere to go, and the row the user swiped away came back silently.
      DebugLog.instance.warning(
        'QueueScreen',
        'Retrait de la file impossible',
        error: error,
      );
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Impossible de retirer « ${song.title} ».')),
      );
      return;
    }
    await _syncActiveQueue();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('« ${song.title} » retiré de la file')),
    );
  }

  Future<void> _playAt(List<Song> queue, int index) async {
    // The queue can shrink between the tap and the call (a song removed
    // from elsewhere): an out-of-range index crashed here.
    if (index < 0 || index >= queue.length) return;
    try {
      await ref
          .read(audioPlayerServiceProvider)
          .playSong(queue[index], queue: queue, index: index);
    } catch (_) {
      // A tap on a row whose file is gone or unreadable: say which, instead
      // of an unhandled error and a tap that did nothing.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            PlaybackFailure.of(queue[index], canSkip: false).message,
          ),
        ),
      );
      return;
    }
    if (mounted) setState(() {});
  }

  String _formatDuration(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) return '$hours:$minutes:$seconds';
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final service = ref.watch(audioPlayerServiceProvider);
    // Rebuilds the highlight when playback moves on its own (notification,
    // lock screen, automatic advance) — the queue list itself only changes
    // through this screen's mutations, which call setState.
    ref.watch(currentIndexProvider);
    ref.watch(currentSongProvider);

    final queue = service.queue;
    final currentIndex = service.currentIndex;

    // Listener, hors gesture arena : il observe le balayage horizontal
    // sans voler leurs gestes aux lignes (la poignée ≡ garde les siens).
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: Stack(
        children: [
          if (queue.isEmpty)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.queue_music_outlined,
                    size: 64,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'La file d\u2019attente est vide',
                    style: textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Lancez un morceau depuis la bibliothèque\npour remplir la file.',
                    textAlign: TextAlign.center,
                    style: textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                ],
              ),
            )
          else
            CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverReorderableList(
                  itemCount: queue.length,
                  onReorderStart: (index) {
                    _reorderActive = true;
                    _reorderFrom = index;
                  },
                  onReorderEnd: _dropNow,
                  // Only reached if [_dropNow] could not end the drag.
                  onReorderItem: _reorder,
                  itemBuilder: (context, index) {
                    final song = queue[index];
                    final isCurrent = index == currentIndex;
                    // `identityHashCode`: the service keeps the same Song
                    // instances across mutations, so this stays stable
                    // while remaining unique even if the same track is
                    // queued twice (Song equality is by id alone).
                    final key =
                        ValueKey('queue_${song.id}_${identityHashCode(song)}');
                    Widget row = _RowExtentProbe(
                      onExtent: _reportRowExtent,
                      child: Material(
                        color: isCurrent
                            ? scheme.primaryContainer.withValues(alpha: 0.45)
                            : Colors.transparent,
                        child: ListTile(
                          // La poignée fait tout, comme Musicolet : la
                          // direction du glisser décide — vertical pour
                          // déplacer, droite pour retirer (voir le suivi
                          // de la poignée dans le State).
                          leading: Listener(
                            // Opaque over a 48 dp square: the handle used to
                            // answer only on its 24 dp glyph, half the
                            // minimum touch target — a drag started a few
                            // pixels off became a list scroll instead.
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (e) =>
                                _handleDragStart(e, song, index, context),
                            onPointerMove: _handleDragMove,
                            onPointerUp: _handleDragEnd,
                            onPointerCancel: _handleDragCancel,
                            // The row's own actions (below) do what the
                            // drag does, for TalkBack and switch access.
                            child: ExcludeSemantics(
                              child: SizedBox.square(
                                dimension: 48,
                                child: Icon(
                                  Icons.drag_handle,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                          title: Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyLarge?.copyWith(
                              color: isCurrent
                                  ? scheme.primary
                                  : scheme.onSurface,
                              fontWeight: isCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            '${song.artist} \u2022 ${song.album}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isCurrent)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Icon(
                                    Icons.graphic_eq_rounded,
                                    size: 18,
                                    color: scheme.primary,
                                    semanticLabel: 'Lecture en cours',
                                  ),
                                ),
                              Text(
                                _formatDuration(song.duration),
                                style: textTheme.labelMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          onTap: () => _playAt(queue, index),
                        ),
                      ),
                    );
                    // The handle is drag-only: a screen-reader or switch
                    // user could neither move nor remove a track with it.
                    // The same three moves, as actions on the row.
                    row = Semantics(
                      selected: isCurrent,
                      customSemanticsActions: {
                        if (index > 0)
                          const CustomSemanticsAction(label: 'Monter'): () =>
                              _reorder(index, index - 1),
                        if (index < queue.length - 1)
                          const CustomSemanticsAction(label: 'Descendre'):
                              () => _reorder(index, index + 1),
                        const CustomSemanticsAction(
                          label: 'Retirer de la file',
                        ): () => unawaited(_remove(index, song)),
                      },
                      child: row,
                    );
                    // Remove drag in flight: the row itself slides right
                    // with the finger, over its emptied slot.
                    if (identical(song, _removeSong)) {
                      row = Transform.translate(
                        offset: Offset(_removeDx, 0),
                        child: row,
                      );
                    }
                    return KeyedSubtree(key: key, child: row);
                  },
                ),
              ],
            ),
          if (_showLocateButton && queue.isNotEmpty)
            Positioned(
              right: 16,
              bottom: 16,
              child: FloatingActionButton.small(
                onPressed: () => _scrollToCurrent(),
                tooltip: 'Aller au morceau en cours',
                child: const Icon(Icons.my_location),
              ),
            ),
        ],
      ),
    );
  }
}

/// Reports the real height of a queue row once it is laid out.
///
/// Every row is the same two-line ListTile, so any row's measurement
/// serves all of them; the parent keeps the value and ignores repeats.
/// Measuring beats guessing: the nominal 72 dp is wrong as soon as text
/// scaling or theme metrics move, and a wrong guess misses the current
/// track by `index × error`.
/// The ≡ handle's reorder recognizer: vertical, like Flutter's own
/// [VerticalMultiDragGestureRecognizer], except that it never decides by
/// itself. Flutter's accepted as soon as the finger had moved past the touch
/// slop vertically, whatever it had done horizontally — so a swipe right to
/// remove, drifting 25 px down on the way, lifted the row into a reorder
/// mid-slide.
///
/// It claims the finger at the touch slop, whatever the direction: a drag
/// that starts on the handle is never a scroll of the list. The queue screen
/// sets [reorder] once the first pixels have shown the direction: true, and
/// the reorder starts; false, and the gesture is held without any drag while
/// the row slides out.
class _HandleReorderRecognizer extends MultiDragGestureRecognizer {
  _HandleReorderRecognizer({super.debugOwner});

  /// The direction call: null until made.
  bool? reorder;

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _HandlePointerState(this, event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'queue handle reorder';
}

class _HandlePointerState extends MultiDragPointerState {
  _HandlePointerState(
    this._owner,
    super.initialPosition,
    super.kind,
    super.gestureSettings,
  );

  final _HandleReorderRecognizer _owner;

  /// Whether this pointer already asked the arena for the gesture.
  bool _claimed = false;

  /// Handed over by the arena once the gesture is ours. Kept, not called
  /// at once: the arena can also give it by default before the direction
  /// is known (every other member gone), and only a reorder starts a drag.
  GestureMultiDragStartCallback? _starter;
  bool _started = false;

  @override
  void checkForResolutionAfterMove() {
    // This recognizer hears each move before the list's scroll (its route is
    // registered first, the handle being deeper), and the distance is never
    // less than its vertical part: at the same slop, the handle wins.
    final moved = pendingDelta!.distance;
    if (!_claimed && moved > computeHitSlop(kind, gestureSettings)) {
      _claimed = true;
      resolve(GestureDisposition.accepted);
    }
    _maybeStart();
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    _starter = starter;
    _maybeStart();
  }

  void _maybeStart() {
    final starter = _starter;
    if (starter == null || _started || _owner.reorder != true) return;
    _started = true;
    starter(initialPosition);
  }
}

class _RowExtentProbe extends StatefulWidget {
  const _RowExtentProbe({required this.onExtent, required this.child});

  final ValueChanged<double> onExtent;
  final Widget child;

  @override
  State<_RowExtentProbe> createState() => _RowExtentProbeState();
}

class _RowExtentProbeState extends State<_RowExtentProbe> {
  /// A post-frame callback is already queued: scheduling another one on
  /// every build stacked a callback (and a measure) per rebuild of every
  /// row. One pending callback is enough — the measure reads the layout
  /// as of the next frame, whatever triggered it.
  bool _callbackPending = false;

  @override
  Widget build(BuildContext context) {
    if (!_callbackPending) {
      _callbackPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _callbackPending = false;
        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize) widget.onExtent(box.size.height);
      });
    }
    return widget.child;
  }
}

/// « File d'attente » with the queue's size and total length under it —
/// how long the queue will play is the first thing a long queue hides.
/// Follows the service's queue, so a removal or a play-next updates it.
class QueueSummaryTitle extends ConsumerWidget {
  const QueueSummaryTitle({super.key, this.style});

  /// Style of the main title; the app bar's own when null.
  final TextStyle? style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.watch(audioPlayerServiceProvider);
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<List<Song>>(
      valueListenable: service.queueListenable,
      builder: (context, queue, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('File d\u2019attente', style: style),
          if (queue.isNotEmpty)
            Text(
              queueSummary(queue),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

/// « 12 morceaux · 47 min » — pure, for the header and its test.
String queueSummary(List<Song> queue) {
  final count = queue.length;
  final totalMs = queue.fold<int>(
    0,
    (sum, s) => sum + (s.duration > 0 ? s.duration : 0),
  );
  final total = Duration(milliseconds: totalMs);
  final hours = total.inHours;
  final minutes = total.inMinutes.remainder(60);
  final length = hours > 0
      ? '$hours h ${minutes.toString().padLeft(2, '0')}'
      : '${total.inMinutes} min';
  return '$count morceau${count > 1 ? 'x' : ''} · $length';
}
