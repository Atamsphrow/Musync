/// PC : du premier appui sur « Sans la voix » à la voix partie et aux paroles
/// en train de s'écrire, avec la vraie file d'attente.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_setup.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

void main() {
  late Directory folder;
  late FakeModelStore store;
  late QueuePlayer player;
  late List<FakeWorker> workers;

  setUp(() {
    debugIsDesktopOverride = true;
    folder = Directory.systemTemp.createTempSync('karaoke_first');
    store = FakeModelStore(folder);
    player = QueuePlayer(demoSongs(3));
    workers = [];
  });
  tearDown(() {
    debugIsDesktopOverride = null;
    folder.deleteSync(recursive: true);
  });

  Future<void> open(WidgetTester tester) => pumpDesktop(
    tester,
    player: player,
    overrides: [
      karaokeFolderProvider.overrideWith((ref) => folder),
      modelStoreProvider.overrideWith((ref) => store),
      generatedLyricsStoreProvider.overrideWith(
        (ref) => GeneratedLyricsStore(folder),
      ),
      karaokeProcessStarterProvider.overrideWithValue(() async {
        workers.add(FakeWorker());
        return workers.last;
      }),
      currentLyricsProvider.overrideWith(
        (ref) => (song: player.songs.first, synced: null, unsynced: null),
      ),
    ],
  );

  /// The disk answers in real time.
  Future<void> settleForReal(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> press(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await settleForReal(tester);
  }

  testWidgets('un appui, un téléchargement, et le reste vient tout seul', (
    tester,
  ) async {
    await open(tester);
    await settleForReal(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await settleForReal(tester);
    await press(tester, 'Télécharger (394 Mo)');
    expect(store.asked, [KaraokeModel.voice]);
    store.receive((KaraokeModel.voice.size / 2).ceil());
    await settleForReal(tester);
    expect(find.text('50 % de 169 Mo'), findsOneWidget);
    await press(tester, 'Continuer à écouter');
    expect(find.byTooltip('Téléchargement : 50 %'), findsOneWidget);
    expect(workers, isEmpty);

    store.finish();
    await settleForReal(tester);
    expect(store.asked, [KaraokeModel.voice, KaraokeModel.lightLyrics]);
    expect(workers.single.voiceJob.song, endsWith('0.mp3'));
    expect(find.byTooltip('La voix va partir'), findsOneWidget);
    workers.single.open(count: 8);
    await settleForReal(tester);
    expect(find.byTooltip('Remettre la voix (V)'), findsOneWidget);
    expect(
      JustAudioMediaKit.soundOf?.call('/music/0.mp3'),
      workers.single.files.instrumental.path,
    );

    // The lyrics follow, once their model is there.
    store.finish();
    workers.single.finish();
    await settleForReal(tester);
    expect(workers, hasLength(2));
    workers.last.say(const LyricsProgress(0.5));
    await settleForReal(tester);
    expect(find.text('Étape 2 sur 2 : Musync écoute la voix'), findsOneWidget);
    expect(find.text('50 %'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await settleForReal(tester);
    expect(JustAudioMediaKit.soundOf?.call('/music/0.mp3'), isNull);
    expect(find.byTooltip('Sans la voix (V)'), findsOneWidget);
    expect(find.byType(KaraokeSetup), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('téléchargement arrêté : la voix reste', (tester) async {
    await open(tester);
    await settleForReal(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await settleForReal(tester);
    await press(tester, 'Télécharger (394 Mo)');
    await press(tester, 'Arrêter');
    expect(find.byTooltip('Sans la voix (V)'), findsOneWidget);
    expect(store.asked, [KaraokeModel.voice]);
    expect(workers, isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });
}
