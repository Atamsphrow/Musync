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
  static final StreamController<bool> _screenOn =
      StreamController<bool>.broadcast();
  static bool _listening = false;

  /// One handler for everything the native side reports on this channel.
  static void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'unlocked':
          _unlocked.add(null);
        case 'screenOff':
          _screenOn.add(false);
        case 'screenOn':
          _screenOn.add(true);
      }
    });
  }

  /// Fires when the user unlocks the phone while the mode is shown.
  static Stream<void> get unlocked {
    _listen();
    return _unlocked.stream;
  }

  /// The screen going off (false) or on (true): power button, timeout.
  static Stream<bool> get screenOn {
    _listen();
    return _screenOn.stream;
  }

  /// Whether the screen is on right now; true when it cannot be told.
  static Future<bool> isInteractive() async {
    try {
      return await _channel.invokeMethod<bool>('isInteractive') ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
  }

  /// Whether the phone is a Samsung (Edge lighting: the band on a
  /// screen-off display).
  static Future<bool> isSamsung() async {
    try {
      return await _channel.invokeMethod<bool>('isSamsung') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Shows the screen-off line [text] as a new notification in [slot] (0 or
  /// 1, alternating), removing the other one.
  static Future<void> showScreenOffLine({
    required String text,
    required int slot,
  }) =>
      _call('showScreenOffLine', {'text': text, 'slot': slot});

  static Future<void> cancelScreenOffLine() => _call('cancelScreenOffLine');

  /// Opens the system page where the screen-off line may pop up.
  static Future<void> openScreenOffSettings() => _call('openScreenOffSettings');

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
