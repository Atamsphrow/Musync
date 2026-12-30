/// PC : la file d'attente préparée d'avance pour le karaoké.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/providers/queue_plan.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

/// Shows what the test wants, and writes down what is asked of it.
class _Karaoke extends KaraokeNotifier {
  _Karaoke(this._shown);

  final KaraokeState _shown;
  final List<String> calls = [];

  @override
  KaraokeState build() => _shown;
  @override
  void prepareQueue() => calls.add('préparer');
  @override
  void stopPreparing() => calls.add('arrêter');
}

class _Models extends KaraokeModelsNotifier {
  @override
  Future<Map<KaraokeModel, ModelStatus>> build() async => const {
    KaraokeModel.voice: ModelReady(),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('les morceaux', () {
    List<int> chosen(QueuePlan plan) => [
      for (final song in plan.songs) song.id,
    ];

    test('chacun une fois, dans l’ordre', () {
      final [first, second, _] = demoSongs(3);
      final plan = QueuePlan.of([second, first, second]);
      expect(chosen(plan), [2, 1]);
      expect(plan.left, plan.songs);
      expect(plan.isWhole, isTrue);
      expect(QueuePlan.of(const []).isOver, isTrue);
    });

    test('ce que le disque peut garder : deux heures de musique', () {
      const hour = 3600000;
      final plan = QueuePlan.of([
        for (final (i, song) in demoSongs(4).indexed)
          song.copyWith(duration: i == 1 ? hour * 2 : hour ~/ 2),
      ]);
      // One that does not fit is left out, not those after it.
      expect(chosen(plan), [1, 3, 4]);
      expect(plan.isWhole, isFalse);
      // Nobody knows how long these are: they take room all the same.
      final unknown = QueuePlan.of([
        for (final song in demoSongs(100)) song.copyWith(duration: 0),
      ]);
      expect(unknown.total, 24);
    });

    test('où ils en sont', () {
      final plan = QueuePlan.of(demoSongs(5));
      final [_, _, _, fourth, fifth] = plan.songs;
      final later = plan.at(left: [fourth, fifth], failed: 1);
      expect(later.ready, 2);
      expect(later.total, 5);
      expect(later.isOver, isFalse);
      expect(later.at(left: const [], failed: 1).isOver, isTrue);
    });
  });

  group('le travail', () {
    late Directory folder;
    late QueuePlayer player;
    late List<FakeWorker> workers;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      folder = Directory.systemTemp.createTempSync('file');
      player = QueuePlayer(demoSongs(3));
      workers = [];
      container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(player),
          karaokeFolderProvider.overrideWith((ref) async => folder),
          generatedLyricsStoreProvider.overrideWith(
            (ref) async => GeneratedLyricsStore(folder),
          ),
          karaokeProcessStarterProvider.overrideWithValue(() async {
            workers.add(FakeWorker());
            return workers.last;
          }),
        ],
      );
      container.listen(karaokeProvider, (_, _) {});
    });
    tearDown(() {
      container.dispose();
      folder.deleteSync(recursive: true);
    });

    Future<void> settle() => settleKaraoke(container);
    KaraokeNotifier karaoke() => container.read(karaokeProvider.notifier);
    QueuePreparation? seen() => container.read(karaokeProvider).preparation;
    String worked() => workers.last.voiceJob.song;

    Future<void> finish() async {
      workers.last
        ..open()
        ..finish();
      await settle();
    }

    test('un morceau après l’autre, la voix restant là', () async {
      installModel(folder, KaraokeModel.voice);
      karaoke().prepareQueue();
      await settle();
      expect(seen(), (ready: 0, failed: 0, total: 3, share: 0, isWhole: true));
      expect(worked(), player.songs[0].filePath);
      workers.last.open(count: 10);
      await settle();
      expect(seen()!.share, inExclusiveRange(0.01, 0.33));
      workers.last.finish();
      await settle();
      expect(seen()!.ready, 1);
      expect(worked(), player.songs[1].filePath);
      await finish();
      expect(worked(), player.songs[2].filePath);
      await finish();
      expect(workers, hasLength(3));
      expect(seen(), (ready: 3, failed: 0, total: 3, share: 1, isWhole: true));
      final state = container.read(karaokeProvider);
      expect(state.isOn, isFalse);
      expect(JustAudioMediaKit.soundOf!(player.songs[0].filePath), isNull);
      karaoke().stopPreparing();
      await settle();
      expect(seen(), isNull);
      // Nothing is left to wait for.
      karaoke().toggle();
      await settle();
      expect(container.read(karaokeProvider).isVoiceGone, isTrue);
      expect(workers, hasLength(3));
    });

    test('de celui qui joue à la fin, puis ceux d’avant', () async {
      installModel(folder, KaraokeModel.voice);
      player.change(player.songs[1], playing: true);
      karaoke().prepareQueue();
      await settle();
      await finish();
      await finish();
      await finish();
      final [first, second, third] = player.songs;
      expect(
        [for (final worker in workers) worker.voiceJob.song],
        [
          for (final song in [second, third, first]) song.filePath,
        ],
      );
      expect(seen()!.ready, 3);
    });

    test('avec les paroles de ceux qui n’en ont pas', () async {
      installModel(folder, KaraokeModel.voice);
      installModel(folder, KaraokeModel.lightLyrics);
      karaoke().prepareQueue();
      await settle();
      expect(workers.last.lyrics!.known, isNull);
      workers.last
        ..open(count: 10)
        ..say(const LyricsProgress(0.1));
      await settle();
      expect(seen()!.ready, 0);
      final before = seen()!.share;
      workers.last.say(const LyricsProgress(0.5));
      await settle();
      expect(seen()!.share, greaterThan(before));
      workers.last
        ..finishVoice()
        ..say(
          const LyricsWritten(
            WrittenLyrics(
              [
                SungLine('La', [SungWord('La', 1, 2)]),
              ],
              language: 'fr',
              isKnown: false,
            ),
          ),
        )
        ..say(const WorkFinished());
      await settle();
      expect(seen()!.ready, 1);
      expect(worked(), player.songs[1].filePath);
    });

    test('celui qu’on écoute en karaoké passe avant', () async {
      installModel(folder, KaraokeModel.voice);
      karaoke().prepareQueue();
      await settle();
      workers.last.open(count: 5);
      player.change(player.songs[2], playing: true);
      karaoke().toggle();
      await settle();
      expect(workers.first.isRunning, isFalse);
      expect(worked(), player.songs[2].filePath);
      await finish();
      expect(worked(), player.songs[0].filePath);
      await finish();
      await finish();
      expect(seen()!.ready, 3);
      expect(workers, hasLength(4));
    });

    test('arrêtée, il ne reste rien à moitié fait', () async {
      installModel(folder, KaraokeModel.voice);
      karaoke().prepareQueue();
      await settle();
      await finish();
      workers.last.open(count: 5);
      await settle();
      final half = workers.last.files.instrumental;
      expect(half.existsSync(), isTrue);
      karaoke().stopPreparing();
      await settle();
      expect(workers.last.isRunning, isFalse);
      expect(half.existsSync(), isFalse);
      expect(workers.first.files.instrumental.existsSync(), isTrue);
      expect(seen(), isNull);
    });

    test('une panne ne retient pas les autres', () async {
      installModel(folder, KaraokeModel.voice);
      karaoke().prepareQueue();
      await settle();
      workers.last.say(const WorkFailed(.song, 'illisible'));
      await settle();
      expect(seen()!.failed, 1);
      expect(worked(), player.songs[1].filePath);
      await finish();
      await finish();
      expect(seen(), (ready: 2, failed: 1, total: 3, share: 1, isWhole: true));
      // Asked for again, it is tried again.
      karaoke().prepareQueue();
      await settle();
      expect(worked(), player.songs[0].filePath);
      expect(seen()!.failed, 0);
    });

    test('attend le modèle, s’il est en route', () async {
      karaoke().prepareQueue();
      await settle();
      expect(workers, isEmpty);
      expect(seen()!.total, 3);
      installModel(folder, KaraokeModel.voice);
      container.invalidate(karaokeModelsProvider);
      await settle();
      expect(worked(), player.songs[0].filePath);
    });
  });

  group('dans la file d’attente', () {
    late _Karaoke karaoke;

    Future<void> show(WidgetTester tester, KaraokeState state) async {
      karaoke = _Karaoke(state);
      await pumpDesktop(
        tester,
        overrides: [
          karaokeProvider.overrideWith(() => karaoke),
          karaokeModelsProvider.overrideWith(_Models.new),
          sidePanelProvider.overrideWith((ref) => SidePanel.queue),
        ],
      );
    }

    testWidgets('un bouton la prépare', (tester) async {
      await show(tester, const KaraokeState());
      expect(find.textContaining('prêt'), findsNothing);
      await tester.tap(find.byTooltip('Préparer la file pour le karaoké'));
      await settle(tester);
      expect(karaoke.calls, ['préparer']);
    });

    testWidgets('où elle en est, et de quoi l’arrêter', (tester) async {
      await show(
        tester,
        const KaraokeState(
          preparation: (
            ready: 1,
            failed: 0,
            total: 12,
            share: 0.1,
            isWhole: true,
          ),
        ),
      );
      expect(find.text('Karaoké : 1 morceau prêt sur 12'), findsOne);
      expect(find.text('10 %'), findsOne);
      await tester.tap(find.byTooltip('Arrêter'));
      await settle(tester);
      expect(karaoke.calls, ['arrêter']);
    });

    testWidgets('finie, ce qui est prêt et ce qui ne l’est pas', (
      tester,
    ) async {
      await show(
        tester,
        const KaraokeState(
          preparation: (
            ready: 11,
            failed: 1,
            total: 12,
            share: 1,
            isWhole: true,
          ),
        ),
      );
      expect(
        find.text('Karaoké : 11 morceaux prêts, 1 en échec (voir le Journal)'),
        findsOne,
      );
      await tester.tap(find.byTooltip('Fermer'));
      expect(karaoke.calls, ['arrêter']);
    });

    const long = (ready: 30, failed: 0, total: 30, share: 1.0, isWhole: false);

    testWidgets('trop longue, elle se prépare à mesure', (tester) async {
      await show(tester, const KaraokeState(isOn: true, preparation: long));
      expect(
        find.text(
          'Karaoké : 30 morceaux prêts. La suite se prépare pendant l’écoute.',
        ),
        findsOne,
      );
      // There will be more to do: closing it would stop that.
      expect(find.byTooltip('Fermer'), findsNothing);
    });

    testWidgets('trop longue, sans le karaoké : deux heures', (tester) async {
      await show(tester, const KaraokeState(preparation: long));
      expect(
        find.text(
          'Karaoké : 30 morceaux prêts, deux heures de musique au plus',
        ),
        findsOne,
      );
    });
  });
}
