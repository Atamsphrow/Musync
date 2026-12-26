/// PC : la tonalité de chaque morceau — entendue sans la voix seulement,
/// retrouvée la fois d'après, et réglée depuis les paroles.
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/features/desktop/ui/karaoke_view.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/providers/song_keys.dart';
import 'package:musync/features/karaoke/ui/key_control.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

/// « Sans la voix », asked for or not, with nothing done about it.
class _Karaoke extends KaraokeNotifier {
  _Karaoke({required this.isOn});

  final bool isOn;

  @override
  KaraokeState build() => KaraokeState(isOn: isOn, isVoiceGone: isOn);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ce que joue le lecteur', () {
    late Directory folder;
    late QueuePlayer player;
    late ProviderContainer container;

    void start() {
      container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(player),
          karaokeFolderProvider.overrideWith((ref) async => folder),
          generatedLyricsStoreProvider.overrideWith(
            (ref) async => GeneratedLyricsStore(folder),
          ),
        ],
      );
      container.listen(karaokeProvider, (_, _) {});
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      folder = Directory.systemTemp.createTempSync('tonalite');
      player = QueuePlayer(demoSongs(3));
      start();
    });
    tearDown(() {
      container.dispose();
      folder.deleteSync(recursive: true);
    });

    SongKeysNotifier keys() => container.read(songKeysProvider.notifier);
    int shown() => container.read(currentKeyProvider);
    double heard(Song song) => JustAudioMediaKit.pitchOf!(song.filePath);
    Matcher higher(int semitones) => closeTo(math.pow(2, semitones / 12), 1e-9);

    test('celle du morceau, sans la voix seulement', () async {
      final [first, second, ...] = player.songs;
      await keys().choose(first, 2);
      expect(shown(), 2);
      expect(heard(first), 1);
      container.read(karaokeProvider.notifier).toggle();
      await settleKaraoke(container);
      expect(heard(first), higher(2));
      expect(heard(second), 1);
      await keys().choose(first, -3);
      expect(heard(first), higher(-3));
      player.change(second, playing: true);
      await settleKaraoke(container);
      expect(shown(), 0);
      container.read(karaokeProvider.notifier).toggle();
      await settleKaraoke(container);
      expect(heard(first), 1);
    });

    test('une demi-octave au plus', () async {
      final song = player.songs.first;
      await keys().choose(song, 7);
      expect(shown(), 6);
      await keys().choose(song, -7);
      expect(shown(), -6);
    });

    test('retrouvée au prochain démarrage, même renommé', () async {
      final [first, second, third] = player.songs;
      await keys().choose(first, 2);
      await keys().choose(second, -1);
      await keys().choose(third, 1);
      await keys().choose(third, 0);
      await keys().movePath(second.filePath, '/musique/autre nom.mp3');
      container.dispose();
      start();
      await container.read(songKeysProvider.future);
      expect(shown(), 2);
      expect(keys().keyOf('/musique/autre nom.mp3'), -1);
      expect(keys().keyOf(second.filePath), 0);
      final saved = (await SharedPreferences.getInstance()).getString(
        'karaoke_song_keys',
      );
      expect(saved, isNot(contains(':0')), reason: 'rien à retenir');
    });

    test('un réglage illisible ne compte pas', () async {
      for (final saved in ['{', '[]', '{"a":"b","c":99}']) {
        SharedPreferences.setMockInitialValues({'karaoke_song_keys': saved});
        container.dispose();
        start();
        final read = await container.read(songKeysProvider.future);
        expect(read.values, everyElement(inInclusiveRange(-6, 6)));
        expect(shown(), 0);
      }
    });
  });

  group('le réglage', () {
    Future<void> show(WidgetTester tester, {required bool isOn}) async {
      await pumpDesktop(
        tester,
        overrides: [karaokeProvider.overrideWith(() => _Karaoke(isOn: isOn))],
      );
    }

    /// Lets the timers of the lyrics view run out.
    Future<void> finish(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
    }

    Finder text(String text) =>
        find.descendant(of: find.byType(KeyControl), matching: find.text(text));

    testWidgets('sous les paroles, dès que la voix part', (tester) async {
      await show(tester, isOn: true);
      expect(text('0'), findsOneWidget);
      await tester.tap(find.byTooltip('Un demi-ton plus haut'));
      await settle(tester);
      await tester.tap(find.byTooltip('Un demi-ton plus haut'));
      await settle(tester);
      expect(text('+2'), findsOneWidget);
      await tester.tap(text('+2'));
      await settle(tester);
      expect(text('0'), findsOneWidget);
      for (var i = 0; i < 6; i++) {
        await tester.tap(find.byTooltip('Un demi-ton plus bas'));
        await settle(tester);
      }
      expect(text('−6'), findsOneWidget);
      final lower = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.remove),
      );
      expect(lower.onPressed, isNull);
      await finish(tester);
    });

    testWidgets('absent quand la voix est là', (tester) async {
      await show(tester, isOn: false);
      expect(find.text('Tonalité'), findsNothing);
      await finish(tester);
    });

    testWidgets('en plein écran aussi', (tester) async {
      await show(tester, isOn: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await settle(tester);
      expect(
        find.descendant(
          of: find.byType(KaraokeView),
          matching: find.text('Tonalité'),
        ),
        findsOneWidget,
      );
      await finish(tester);
    });
  });
}
