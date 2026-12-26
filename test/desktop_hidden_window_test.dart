// PC : fenêtre réduite ou cachée près de l'horloge, Musync suit toujours la
// musique — paroles flottantes, volet multimédia, icône.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/platform/desktop_binding.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/library/data/models/song.dart';

import 'desktop_shell_harness.dart';

const _channel = MethodChannel('musync/window');

/// The PC's binding, under test conditions.
class _Binding extends AutomatedTestWidgetsFlutterBinding
    with FramesWhileHidden {}

/// A player whose track can change, as it does at the end of each song.
class _LivePlayer extends FakePlayer {
  _LivePlayer() : super(song: demoSongs().first);

  final _songs = StreamController<Song?>.broadcast();

  @override
  Stream<Song?> get currentSongStream => _songs.stream;

  void moveTo(Song next) {
    song = next;
    _songs.add(next);
  }
}

void main() {
  _Binding();
  setUp(() => debugIsDesktopOverride = true);
  tearDown(() => debugIsDesktopOverride = null);

  /// What Flutter's Windows side says when the window comes and goes.
  Future<void> say(WidgetTester tester, String state) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/lifecycle',
        const StringCodec().encodeMessage('AppLifecycleState.$state'),
        (_) {},
      );

  Future<(_LivePlayer, List<MethodCall>)> open(WidgetTester tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      return switch (call.method) {
        'startMedia' || 'openLyrics' => true,
        'takeFiles' => const <String>[],
        _ => null,
      };
    });
    final player = _LivePlayer();
    await pumpDesktop(
      tester,
      player: player,
      prefs: {FloatingLyricsNotifier.shownKey: true},
      overrides: [
        desktopWindowProvider.overrideWith((ref) {
          final window = DesktopWindow(isAvailable: true);
          ref.onDispose(window.dispose);
          return window;
        }),
      ],
    );
    return (player, calls);
  }

  testWidgets('cachée, la fenêtre laisse les autres suivre le morceau', (
    tester,
  ) async {
    final (player, calls) = await open(tester);
    Object? last(String method) =>
        calls.lastWhere((call) => call.method == method).arguments;
    expect((last('lyrics')! as Map)['title'], 'Été indien');

    await say(tester, 'hidden');
    expect(tester.binding.framesEnabled, isFalse);
    await settle(tester);
    calls.clear();
    player.moveTo(player.songs[1]);
    await settle(tester);

    expect(last('mediaTrack'), ['La bohème', 'Charles Aznavour']);
    expect((last('tray')! as List)[1], 'La bohème – Charles Aznavour');
    expect((last('lyrics')! as Map)['title'], 'La bohème');
    await say(tester, 'resumed');
    await tester.pump(const Duration(seconds: 6));
  });
}
