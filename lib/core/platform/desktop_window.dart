/// PC : ce que Musync demande à Windows lui-même — le plein écran, le volet
/// multimédia, la fenêtre des paroles flottantes, l'icône près de l'horloge
/// et les fichiers ouverts depuis l'Explorateur.
///
/// The other side is windows/runner/flutter_window.cpp.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/debug_log.dart';

/// Something Windows tells Musync: a media button, a click in the floating
/// lyrics, files dropped on the window.
typedef DesktopWindowEvent = ({String name, Object? value});

class DesktopWindow {
  DesktopWindow({bool? isAvailable})
    : isAvailable = isAvailable ?? Platform.isWindows {
    if (!this.isAvailable) return;
    _channel.setMethodCallHandler((call) async {
      _events.add((name: call.method, value: call.arguments));
    });
  }

  static const MethodChannel _channel = MethodChannel('musync/window');

  /// False on Linux, where Musync only runs for trials: nothing below does
  /// anything there.
  final bool isAvailable;

  final _events = StreamController<DesktopWindowEvent>.broadcast();
  Stream<DesktopWindowEvent> get events => _events.stream;

  Future<void> setFullScreen(bool fullScreen) =>
      _invoke<void>('setFullScreen', [fullScreen]);

  /// Leaves the place to the other windows; the taskbar brings Musync back.
  Future<void> minimize() => _invoke<void>('minimize');

  /// Brings Musync back in front.
  Future<void> reveal() => _invoke<void>('reveal');

  /// Shows the floating lyrics at [frame] — left, top, right, bottom — or
  /// where Windows' side puts them by default. False when they cannot open.
  Future<bool> openLyrics([List<int>? frame]) async =>
      await _invoke<bool>('openLyrics', frame ?? const <int>[]) ?? false;

  Future<void> closeLyrics() => _invoke<void>('closeLyrics');

  Future<void> sendLyrics(Map<String, Object?> content) =>
      _invoke<void>('lyrics', content);

  /// Declares Musync as a player to Windows. False when it has no media
  /// flyout.
  Future<bool> startMedia() async => await _invoke<bool>('startMedia') ?? false;

  Future<void> setMediaTrack({required String title, required String artist}) =>
      _invoke<void>('mediaTrack', [title, artist]);

  Future<void> setMediaPlaying(bool playing) =>
      _invoke<void>('mediaPlaying', [playing]);

  Future<void> setMediaCover(Uint8List? image) =>
      _invoke<void>('mediaCover', [image]);

  /// The files opened with Musync so far. The next ones come as « openFiles »
  /// events.
  Future<List<String>> takeFiles() async => [
    ...?await _invoke<List<Object?>>('takeFiles'),
  ].whereType<String>().toList();

  /// The icon near the clock. While it is there, closing the window only hides
  /// it.
  Future<void> setTray({
    required bool enabled,
    required String tooltip,
    required bool playing,
    required bool lyricsShown,
  }) => _invoke<void>('tray', [enabled, tooltip, playing, lyricsShown]);

  /// Really leaves, icon near the clock or not.
  Future<void> quit() => _invoke<void>('quit');

  /// None of this is worth stopping the music for: a refusal is recorded, and
  /// the caller goes on without.
  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    if (!isAvailable) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      _report(method, error);
    } on MissingPluginException catch (error) {
      _report(method, error);
    }
    return null;
  }

  void _report(String method, Exception error) => DebugLog.instance.warning(
    'Fenêtre',
    'Windows a refusé « $method »',
    error: error,
  );

  void dispose() {
    if (isAvailable) _channel.setMethodCallHandler(null);
    unawaited(_events.close());
  }
}

final desktopWindowProvider = Provider<DesktopWindow>((ref) {
  final window = DesktopWindow();
  ref.onDispose(window.dispose);
  return window;
});
