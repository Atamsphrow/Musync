/// Showing a message without building a queue behind it.
library;

import 'package:flutter/material.dart';

extension SnackBarQueue on ScaffoldMessengerState {
  /// Shows [snackBar], replacing anything already on screen or waiting.
  ///
  /// `showSnackBar` queues. Two calls close together — and this app makes them
  /// constantly, between a guess, a save and a rescan — play one after the
  /// other, so the user sits through a chain of banners about a thing they
  /// already did. Worse, only the last one's action is reachable, because the
  /// earlier ones vanish before they can be pressed.
  ///
  /// Only the most recent message is ever true anyway: it describes the state
  /// the app is in now. The ones behind it describe the past.
  void showOnly(SnackBar snackBar) {
    clearSnackBars();
    showSnackBar(snackBar);
  }
}

/// A messenger where every message goes away by itself, within three seconds.
///
/// Flutter leaves one that has a button there until it is answered: it would
/// cover the lyrics, or the bottom of a list, for a whole song. What a button
/// undoes can also be undone later, in Paramètres › Historique.
class PassingMessenger extends ScaffoldMessenger {
  const PassingMessenger({super.key, required super.child});

  /// How long a message stays once it has come in, whatever it asked for.
  static const Duration longest = Duration(milliseconds: 2500);

  @override
  ScaffoldMessengerState createState() => _PassingMessengerState();
}

class _PassingMessengerState extends ScaffoldMessengerState {
  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) => super.showSnackBar(
    SnackBar(
      content: snackBar.content,
      duration: snackBar.duration > PassingMessenger.longest
          ? PassingMessenger.longest
          : snackBar.duration,
      action: snackBar.action,
      persist: false,
    ),
    snackBarAnimationStyle: snackBarAnimationStyle,
  );
}

/// The app's one messenger, reachable without a `BuildContext`.
///
/// Needed so a snackbar can be dismissed from the lifecycle observer below,
/// which has no widget of its own.
final GlobalKey<ScaffoldMessengerState> appMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// Clears the banner on the way out of the app.
///
/// Flutter counts a snackbar's life with an ordinary `Timer`, and timers do not
/// run while the engine is paused. So a message shown a second before the user
/// switched away still had most of its time left on returning, and read as
/// stuck, long after the thing it described.
///
/// A message about something that just happened is stale the moment you leave.
/// Dismissing it is not losing information — the undo also lives in
/// Paramètres › Historique, and the failures are all in the Journal.
class SnackBarLifecycle extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `paused` and `hidden` only. `inactive` fires for the notification shade
    // and for a permission dialog, neither of which means the user has left.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      appMessengerKey.currentState?.clearSnackBars();
    }
  }
}
