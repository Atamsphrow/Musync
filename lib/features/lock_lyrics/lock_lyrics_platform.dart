/// Le pont natif du mode veille paroles : s'afficher par-dessus l'écran
/// verrouillé, savoir s'il est verrouillé, revenir devant, et apprendre le
/// déverrouillage (canal `com.atamsphrow.musync/screen`, MainActivity).
library;

import 'dart:async';

import 'package:flutter/services.dart';

class LockLyricsPlatform {
  LockLyricsPlatform._();

  static const MethodChannel _channel = MethodChannel(
    'com.atamsphrow.musync/screen',
  );

  static final StreamController<void> _unlocked =
      StreamController<void>.broadcast();
  static bool _listening = false;

  /// Fires when the user unlocks the phone while the mode is shown.
  static Stream<void> get unlocked {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'unlocked') _unlocked.add(null);
      });
    }
    return _unlocked.stream;
  }

  /// Shows Musync over the lock screen (and turns the screen on), or not.
  static Future<void> setShowOverLock(bool on) =>
      _call('setShowOverLock', {'on': on});

  /// Brings Musync to the front — from the notification's button.
  static Future<void> bringToFront() => _call('bringToFront');

  /// Whether the phone is locked right now; false when it cannot be told.
  static Future<bool> isLocked() async {
    try {
      return await _channel.invokeMethod<bool>('isLocked') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Whether the phone's always-on display is on: true, false, or null
  /// when the phone does not say (or has none it reports).
  static Future<bool?> alwaysOnDisplay() async {
    try {
      return await _channel.invokeMethod<bool>('alwaysOnDisplay');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> _call(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Not Android (tests): nothing to show over.
    } on PlatformException {
      // Best effort: the page still works, unlocked.
    }
  }
}
