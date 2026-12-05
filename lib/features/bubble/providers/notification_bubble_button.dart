/// The lyrics-bubble button of the media notification, in place of Stop.
///
/// The notification is drawn by the vendored just_audio_background, which
/// asks the app for this one control (see
/// `JustAudioBackground.replaceStopWith`) and hands its taps back
/// (`JustAudioBackground.onCustomAction`).
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:audio_service/audio_service.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:musync/features/bubble/providers/lyrics_everywhere.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_screen.dart';
import 'package:musync/core/services/debug_log.dart';

/// The custom action's name.
const String kToggleBubbleAction = 'musync_toggle_bubble';

/// The custom action that opens « Veille paroles ».
const String kLockLyricsAction = 'musync_lock_lyrics';

/// « Veille paroles » in the expanded notification: opens it, or closes it
/// when it is [open].
MediaControl lockLyricsControl({required bool open}) => MediaControl(
  androidIcon: 'drawable/ic_notification_lock_lyrics',
  label: open ? 'Quitter la veille paroles' : 'Veille paroles',
  action: MediaAction.custom,
  // One action name per state: Android keeps a custom button as long as
  // its action is the same, so a new icon or label alone never showed.
  customAction: CustomMediaAction(
    name: '$kLockLyricsAction${open ? '_open' : '_closed'}',
  ),
);

/// The control for a bubble that is [active] or not.
MediaControl bubbleControl({required bool active}) => MediaControl.custom(
  androidIcon: active
      ? 'drawable/ic_notification_bubble_off'
      : 'drawable/ic_notification_bubble',
  label: active
      ? 'Arrêter $kLyricsEverywhereName'
      : kLyricsEverywhereName,
  // One action name per state, for the same reason as the veille button.
  name: '$kToggleBubbleAction${active ? '_on' : '_off'}',
);

/// Installs the button and keeps it in step with the bubble. Android only.
///
/// Without the « display over other apps » permission the button is left
/// out and Stop stays: from a notification, Android 12+ cannot open the
/// settings page where that permission is granted, so the tap could only
/// fail. The permission is checked again whenever the bubble's state moves
/// and when the app returns to the foreground ([refreshNotificationBubbleButton]).
void startNotificationBubbleButton(WidgetRef ref) {
  if (!Platform.isAndroid) return;
  JustAudioBackground.onCustomAction = (name) async {
    if (name.startsWith(kLockLyricsAction)) {
      await openLockLyricsFromNotification();
      return;
    }
    if (!name.startsWith(kToggleBubbleAction)) return;
    try {
      // « Paroles partout » : the same switch as the player's button. No
      // settings page from a notification: the bubble only if allowed.
      if (ref.read(lyricsEverywhereActiveProvider)) {
        await stopLyricsEverywhere(ref);
      } else {
        await startLyricsEverywhere(ref, askBubblePermission: false);
      }
    } catch (error, stack) {
      DebugLog.instance.error(
        'Bulle',
        'Bouton de la notification : bascule impossible',
        error: error,
        stackTrace: stack,
      );
    }
  };
  ref.listenManual<bool>(
    lyricsEverywhereActiveProvider,
    (_, _) => unawaited(refreshNotificationBubbleButton(ref)),
  );
  // The veille button says whether it opens or closes.
  LockLyricsScreen.openNotifier.addListener(
    () => unawaited(refreshNotificationBubbleButton(ref)),
  );
  unawaited(refreshNotificationBubbleButton(ref));
}

/// Redraws the button for the bubble's current state and permission.
Future<void> refreshNotificationBubbleButton(WidgetRef ref) async {
  if (!Platform.isAndroid) return;
  var granted = false;
  try {
    granted = await FlutterOverlayWindow.isPermissionGranted();
  } catch (_) {
    // Unknown: the safe side is Stop, which always works.
  }
  JustAudioBackground.replaceStopWith = granted
      ? bubbleControl(active: ref.read(lyricsEverywhereActiveProvider))
      : null;
  // Bringing Musync forward from a notification is only allowed with the
  // same permission.
  JustAudioBackground.extraControls = granted
      ? [lockLyricsControl(open: LockLyricsScreen.isOpen)]
      : const [];
  JustAudioBackground.refreshControls();
}
