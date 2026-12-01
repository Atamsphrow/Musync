/// Removes the media notification after a while in pause.
library;

import 'dart:async';

/// Runs [onExpire] once playback has stayed paused for [timeout].
///
/// Only while paused with something loaded: playing, or no player at all,
/// cancels it. Any use meanwhile — a seek, a skip — starts the wait over:
/// the notification goes away when nobody has touched it, not five minutes
/// after the pause whatever happened since.
class IdleStopTimer {
  IdleStopTimer({required this.timeout, required this.onExpire});

  final Duration timeout;
  final Future<void> Function() onExpire;

  Timer? _timer;
  bool _waiting = false;

  /// Whether the countdown runs.
  bool get isRunning => _timer != null;

  /// The player's state changed: [playing], and whether a source is loaded
  /// ([active] — an idle, stopped player has no notification to remove).
  void update({required bool playing, required bool active}) {
    final shouldWait = !playing && active;
    if (shouldWait == _waiting) return;
    _waiting = shouldWait;
    if (shouldWait) {
      _start();
    } else {
      cancel();
    }
  }

  /// Someone used the player (seek, skip): the wait starts over.
  void touch() {
    if (_waiting) _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer(timeout, () {
      _timer = null;
      _waiting = false;
      unawaited(onExpire());
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
