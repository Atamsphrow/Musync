/// PC : les calculs du karaoké sur la carte graphique — l'essai contre le
/// processeur, et le retour au processeur si elle fait défaut.
///
/// Une carte n'est essayée pour de vrai que si les bibliothèques sont données
/// par MUSYNC_ORT, MUSYNC_LIBMPV et MUSYNC_WEBGPU, et qu'il y en a une :
/// simulée, elle convient. Sans elle, il reste vérifié que le module se charge
/// et que le travail se fait.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/heavy_network.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/graphics_card.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/karaoke_fakes.dart';
import 'helpers/karaoke_trials.dart';
import 'helpers/tiny_voice_model.dart';

const _fast = CardTrial(
  card: 'Radeon RX 7600',
  isRight: true,
  took: Duration(milliseconds: 260),
  processorTook: Duration(milliseconds: 2600),
);

const _lyrics = WrittenLyrics(
  [
    SungLine('Oh', [SungWord('Oh', 1, 2)]),
  ],
  language: 'fr',
  isKnown: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('karaoké '));
  tearDown(() => folder.deleteSync(recursive: true));

  group('ce que vaut une carte', () {
    CardTrial trial(int took, {bool isRight = true}) => CardTrial(
      card: 'Carte',
      isRight: isRight,
      took: Duration(milliseconds: took),
      processorTook: const Duration(milliseconds: 3000),
    );

    test('elle est gardée dès qu’elle fait gagner du temps', () {
      expect(_fast.speedUp, 10);
      expect(_fast.isWorthIt, isTrue);
      expect(trial(2500).isWorthIt, isTrue);
      // Nobody would notice.
      expect(trial(2800).isWorthIt, isFalse);
      expect(trial(9000).isWorthIt, isFalse);
    });

    test('mais pas si elle se trompe', () {
      expect(trial(1000, isRight: false).isWorthIt, isFalse);
      expect(const CardTrial.none().isWorthIt, isFalse);
      expect(const CardTrial.failed('Carte').isWorthIt, isFalse);
    });

    test('ce qui ne s’entendrait pas n’est pas une erreur', () {
      Float32List list(List<double> values) => Float32List.fromList(values);
      final expected = list([1, -2, 3, 0]);
      expect(isSameAnswer(list([1, -2, 3, 0]), expected), isTrue);
      expect(isSameAnswer(list([1.01, -2, 3, 0]), expected), isTrue);
      expect(isSameAnswer(list([1.1, -2, 3, 0]), expected), isFalse);
      expect(isSameAnswer(list([1, -2, 0, 0]), expected), isFalse);
      expect(isSameAnswer(list([1, -2, double.nan, 0]), expected), isFalse);
      expect(isSameAnswer(list([1, -2, 3]), expected), isFalse);
      expect(isSameAnswer(Float32List(4), Float32List(4)), isTrue);
    });
  });

  test('une carte qui a peu de mémoire en prend moins à la fois', () {
    // As Windows gives it: a GeForce 940M, and the graphics of a processor.
    for (final memory in ['1988 MB', '2948 MB', '128 MB']) {
      expect(cardChoices(memory), {
        'powerPreference': 'high-performance',
        'maxNumPendingDispatches': '1',
        'preferredLayout': 'NCHW',
      });
    }
    for (final memory in ['4018 MB', '8020 MB', '', 'MB', null]) {
      expect(cardChoices(memory).keys, ['powerPreference']);
    }
  });

  group('ce que Musync et son processus se disent', () {
    test('la carte à employer', () {
      const use = CardUse(
        module: r'C:\Musync\carte.dll',
        trusted: 'Radeon',
        processorTook: Duration(milliseconds: 2150),
      );
      const voice = RemoveVoiceJob(
        onnxRuntime: 'o',
        card: use,
        model: 'm',
        libmpv: 'l',
        song: 's',
        folder: 'f',
        name: 'n',
      );
      final copy = WorkerJob.decode(voice.encode());
      expect(copy.encode(), voice.encode());
      expect(copy.card?.module, use.module);
      expect(copy.card?.trusted, use.trusted);
      expect(copy.card?.processorTook, use.processorTook);
      const lyrics = WriteLyricsJob(
        onnxRuntime: 'o',
        lyrics: LyricsBrief(
          isPrecise: false,
          encoder: 'e',
          decoder: 'd',
          vocabulary: 'm',
        ),
        voice: 'v',
      );
      expect(WorkerJob.decode(lyrics.encode()).card, isNull);
    });

    test('ce qu’elle vaut', () {
      final told = WorkerEvent.decode(const CardTried(_fast).encode());
      final trial = (told! as CardTried).trial;
      expect(trial.card, _fast.card);
      expect(trial.isRight, isTrue);
      expect(
        (trial.took, trial.processorTook),
        (_fast.took, _fast.processorTook),
      );
      final failed = WorkerEvent.decode(
        const CardTried(CardTrial.failed('Carte', error: 'perdue')).encode(),
      );
      expect((failed! as CardTried).trial.error, 'perdue');
      final trying = WorkerEvent.decode(const TryingCard('Carte').encode());
      expect((trying! as TryingCard).card, 'Carte');
      final stopped = WorkerEvent.decode(const CardStopped('lost').encode());
      expect((stopped! as CardStopped).message, 'lost');
    });
  });

  group('dans Musync', () {
    late QueuePlayer player;
    late List<FakeWorker> workers;
    late ProviderContainer container;

    /// [module]: what ONNX Runtime's library for graphics cards holds.
    void start({String? module = 'module', int songs = 3}) {
      final library = File(p.join(folder.path, 'carte.dll'));
      if (module != null) {
        library.writeAsStringSync(module);
      } else if (library.existsSync()) {
        library.deleteSync();
      }
      player = QueuePlayer([
        for (var i = 0; i < songs; i++)
          Song(
            id: i + 1,
            title: 'Titre $i',
            artist: 'Artiste',
            album: 'Album',
            duration: 240000,
            filePath: p.join(folder.path, '$i.mp3'),
          ),
      ]);
      for (final song in player.songs) {
        File(song.filePath).writeAsBytesSync(List.filled(4096, 7));
      }
      workers = [];
      container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(player),
          karaokeFolderProvider.overrideWith((ref) async => folder),
          generatedLyricsStoreProvider.overrideWith(
            (ref) async =>
                GeneratedLyricsStore(Directory(p.join(folder.path, 'paroles'))),
          ),
          karaokeLibrariesProvider.overrideWithValue((
            onnxRuntime: 'onnxruntime.dll',
            graphicsCard: library.path,
            libmpv: 'libmpv-2.dll',
          )),
          karaokeProcessStarterProvider.overrideWithValue(() async {
            workers.add(FakeWorker());
            return workers.last;
          }),
        ],
      )..listen(karaokeProvider, (_, _) {});
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      installModel(folder, KaraokeModel.voice);
      start();
    });
    tearDown(() async {
      // Lets go of its files.
      await settleKaraoke(container);
      container.dispose();
    });

    Future<void> settle() => settleKaraoke(container);
    KaraokeState state() => container.read(karaokeProvider);
    Future<GraphicsCardState> card() =>
        container.read(graphicsCardProvider.future);
    Future<void> turnOn() async {
      container.read(karaokeProvider.notifier).toggle();
      await settle();
    }

    /// The worker is done with the song, but for the card's trial.
    Future<void> removeVoice() async {
      workers.last.open(count: 41);
      workers.last.files.voice.writeAsStringSync('voix');
      await settle();
    }

    Future<void> tryCard(CardTrial trial) async {
      workers.last
        ..say(TryingCard(trial.card))
        ..say(CardTried(trial))
        ..say(const WorkFinished());
      await settle();
    }

    test(
      'le premier morceau la met à l’essai, les suivants en profitent',
      () async {
        await turnOn();
        expect(workers.single.voiceJob.card?.trusted, isNull);
        expect(
          workers.single.voiceJob.card?.module,
          p.join(folder.path, 'carte.dll'),
        );
        await removeVoice();
        // It is heard without waiting for the trial.
        expect(state().isVoiceGone, isTrue);
        await tryCard(_fast);
        expect((await card()).trials[KaraokeModel.voice]?.card, _fast.card);
        expect(workers, hasLength(2));
        final use = workers.last.voiceJob.card;
        expect(use?.trusted, _fast.card);
        expect(use?.processorTook, _fast.processorTook);

        // It is remembered.
        container.dispose();
        start();
        await turnOn();
        expect(workers.single.voiceJob.card?.trusted, _fast.card);
        expect((await card()).trials[KaraokeModel.voice]?.speedUp, 10);
      },
    );

    test('trop lente ou absente, elle n’est plus dérangée', () async {
      for (final trial in const [
        CardTrial(
          card: 'UHD Graphics',
          isRight: true,
          took: Duration(seconds: 5),
          processorTook: Duration(seconds: 3),
        ),
        CardTrial.none(),
        CardTrial.failed('Carte', error: 'perdue'),
      ]) {
        await container.read(graphicsCardProvider.notifier).want(true);
        await turnOn();
        await removeVoice();
        await tryCard(trial);
        expect(workers.last.voiceJob.card, isNull, reason: trial.card);
        expect(state().failure, isNull);
        await turnOn();
        await container.read(karaokeProvider.notifier).clearInstrumentals();
      }
    });

    test('chaque réseau a son essai, sauf si la voix a dit non', () async {
      installModel(folder, KaraokeModel.lightLyrics);
      await turnOn();
      await removeVoice();
      // The lyrics written meanwhile are the processor's.
      workers.single.say(const LyricsWritten(_lyrics));
      await tryCard(_fast);
      expect((await card()).trials.keys, [KaraokeModel.voice]);

      container.read(karaokeProvider.notifier).writeLyrics(player.song!);
      await settle();
      expect(workers.last.lyricsJob.card, isNotNull);
      expect(workers.last.lyricsJob.card?.trusted, isNull);
      workers.last.say(const LyricsWritten(_lyrics));
      await tryCard(_fast);
      expect((await card()).trials.keys, [
        KaraokeModel.voice,
        KaraokeModel.lightLyrics,
      ]);
      await container
          .read(graphicsCardProvider.notifier)
          .record(KaraokeModel.voice, const CardTrial.none());
      for (final model in KaraokeModel.values) {
        expect((await card()).useFor(model), isNull);
      }
    });

    test(
      'elle plante pendant l’essai : le morceau est là quand même',
      () async {
        await turnOn();
        await removeVoice();
        workers.single.say(const TryingCard('Carte'));
        await settle();
        workers.single.kill();
        await settle();
        expect(state().isVoiceGone, isTrue);
        expect(state().failure, isNull);
        final trial = (await card()).trials[KaraokeModel.voice]!;
        expect((trial.card, trial.isRight), ('Carte', false));
        expect(workers.last.voiceJob.card, isNull);
      },
    );

    test('elle ne répond pas : plus aucun réseau ne la dérange', () async {
      await turnOn();
      await removeVoice();
      workers.single
        ..say(const TryingCard('Carte'))
        ..say(const WorkFailed(WorkFailure.stuck, 'No answer'));
      await settle();
      expect(state().isVoiceGone, isTrue);
      expect(state().failure, isNull);
      expect((await card()).hasNoCard, isTrue);
      for (final model in KaraokeModel.values) {
        expect((await card()).useFor(model), isNull);
      }
    });

    test('l’essai continue si rien d’autre n’attend', () async {
      container.dispose();
      start(songs: 1);
      installModel(folder, KaraokeModel.lightLyrics);
      await turnOn();
      await removeVoice();
      workers.single
        ..say(const LyricsWritten(_lyrics))
        ..say(const TryingCard('Carte'));
      await settle();
      // All there is to hear and to read is there already.
      expect(state().isVoiceGone, isTrue);
      expect(state().lyrics, isNull);
      player.seekTo(Duration.zero).ignore();
      await settle();
      expect(workers.single.isRunning, isTrue);

      // More is asked for: the card can wait.
      container
          .read(karaokeProvider.notifier)
          .writeLyrics(player.song!, language: 'fr');
      await settle();
      expect(workers, hasLength(2));
      expect(workers.first.isRunning, isFalse);
      expect(workers.last.lyricsJob.card, isNotNull);
      expect((await card()).trials, isEmpty);
      expect(state().lyrics, isA<ListeningToVoice>());
    });

    for (final (what, cause) in const [
      ('fait défaut', WorkFailure.memory),
      ('ne répond plus', WorkFailure.stuck),
    ]) {
      test('elle $what ensuite : le processeur reprend le morceau', () async {
        await container
            .read(graphicsCardProvider.notifier)
            .record(KaraokeModel.voice, _fast);
        await turnOn();
        expect(workers.single.voiceJob.card?.trusted, _fast.card);
        workers.single
          ..open(count: 3)
          ..say(WorkFailed(cause, 'out of memory'));
        await settle();
        expect(state().failure, isNull);
        expect(workers, hasLength(2));
        expect(p.basename(workers.last.voiceJob.song), '0.mp3');
        expect(workers.last.voiceJob.card, isNull);
        expect((await card()).isAside, isTrue);

        // Until Musync is started again.
        container.dispose();
        start();
        expect((await card()).isAside, isFalse);
        expect((await card()).useFor(KaraokeModel.voice)?.trusted, _fast.card);
      });
    }

    test('elle s’arrête en route : le processeur continue sans elle', () async {
      await container
          .read(graphicsCardProvider.notifier)
          .record(KaraokeModel.voice, _fast);
      await turnOn();
      workers.single
        ..open(count: 3)
        ..say(const CardStopped('device lost'));
      await settle();
      // Nothing is done again.
      expect(workers.single.isRunning, isTrue);
      expect(state().failure, isNull);
      expect((await card()).isAside, isTrue);
      await removeVoice();
      workers.single.say(const WorkFinished());
      await settle();
      expect(state().isVoiceGone, isTrue);
      expect(workers, hasLength(2));
      expect(workers.last.voiceJob.card, isNull);
    });

    test('ce qui n’est pas de sa faute est dit comme avant', () async {
      await container
          .read(graphicsCardProvider.notifier)
          .record(KaraokeModel.voice, _fast);
      await turnOn();
      workers.single.say(const WorkFailed(WorkFailure.song, 'illisible'));
      await settle();
      expect(state().failure, 'Ce morceau n’a pas pu être lu.');
      expect((await card()).isAside, isFalse);
    });

    test(
      'éteinte, elle ne sert à rien ; rallumée, elle est réessayée',
      () async {
        final notifier = container.read(graphicsCardProvider.notifier);
        await notifier.record(KaraokeModel.voice, _fast);
        await notifier.want(false);
        expect((await card()).useFor(KaraokeModel.voice), isNull);
        container.dispose();
        start();
        expect((await card()).isWanted, isFalse);
        await container.read(graphicsCardProvider.notifier).want(true);
        expect((await card()).trials, isEmpty);
        final use = (await card()).useFor(KaraokeModel.voice)!;
        expect(use.trusted, isNull);
      },
    );

    test('un module mis à jour remet la carte à l’essai', () async {
      await container
          .read(graphicsCardProvider.notifier)
          .record(KaraokeModel.voice, _fast);
      container.dispose();
      start();
      expect((await card()).trials, isNotEmpty);
      container.dispose();
      start(module: 'plus récent');
      expect((await card()).trials, isEmpty);
    });

    test('jugée seule par Musync 2.16, elle est réessayée', () async {
      SharedPreferences.setMockInitialValues({
        'karaoke_card_trials': jsonEncode({
          'module': 'module'.length,
          KaraokeModel.voice.name: const CardTrial(
            card: 'GeForce 940M',
            isRight: true,
            took: Duration(milliseconds: 2600),
            processorTook: Duration(milliseconds: 2600),
          ),
        }),
      });
      container.dispose();
      start();
      final use = (await card()).useFor(KaraokeModel.voice);
      expect(use, isNotNull);
      expect(use?.trusted, isNull);
    });

    test('sans son module, tout se fait comme avant', () async {
      container.dispose();
      start(module: null);
      expect((await card()).module, isNull);
      await turnOn();
      expect(workers.single.voiceJob.card, isNull);
    });
  });

  group('la vraie carte', skip: skippedCard, () {
    late OnnxRuntime runtime;
    setUp(() => runtime = OnnxRuntime.open(onnxLibrary!));
    tearDown(() => runtime.dispose());

    /// Whether [trial] could take place: GitHub's Windows machines have no
    /// real card.
    bool canTell(CardTrial trial) {
      final error = trial.error;
      final isUnfit = error?.contains('No supported adapters') ?? false;
      if (trial.card.isNotEmpty && !isUnfit) return true;
      expect(error, isUnfit ? isNotNull : isNull);
      markTestSkipped('pas de carte utilisable sur cette machine');
      return false;
    }

    test('répond comme le processeur', () async {
      final model = File(p.join(folder.path, 'modèle.onnx'))
        ..writeAsBytesSync(tinyVoiceModel);
      final card = runtime.findCard(cardLibrary!);
      final network = HeavyNetwork(runtime, model.path);
      final trial = network.findCard(cardLibrary!) == null
          ? const CardTrial.none()
          : network.tryCard(
              const {
                'mix': [1, 2, 343980],
                'mag': [1, 4, 2048, 336],
              },
              const ['spec', 'wav'],
            );
      if (!canTell(trial)) return;
      expect(trial.error, isNull);
      expect(trial.isRight, isTrue);
      expect(trial.took, greaterThan(Duration.zero));
      expect(trial.processorTook, greaterThan(Duration.zero));
      network.dispose();
      final onCard = HeavyNetwork(runtime, model.path, card: card);
      final mix = runtime.floats(const [1, 2, 343980]);
      final mag = runtime.floats(const [1, 4, 2048, 336]);
      mix.floats.fillRange(0, mix.floats.length, 4);
      final [wave] = onCard.run({'mix': mix, 'mag': mag}, const ['wav']);
      expect(wave.shape, [1, 4, 2, 343980]);
      expect(wave.floats.last, 1);
      for (final tensor in [mix, mag, wave]) {
        tensor.dispose();
      }
      onCard.dispose();
    });

    test('un module illisible, une carte qui ne sait pas faire', () async {
      final module = File(p.join(folder.path, 'module.dll'))
        ..writeAsStringSync('rien');
      expect(
        () => runtime.findCard(module.path),
        throwsA(isA<OnnxException>()),
      );
      final model = File(p.join(folder.path, 'modèle.onnx'))
        ..writeAsBytesSync(tinyVoiceModel);
      final network = HeavyNetwork(runtime, model.path);
      if (network.findCard(cardLibrary!) == null) return;
      final trial = network.tryCard(
        // Not what this network takes.
        const {
          'mix': [1, 2, 7],
          'mag': [1, 4, 2048, 336],
        },
        const ['spec', 'wav'],
      );
      expect(trial.isRight, isFalse);
      expect(trial.error, isNotEmpty);
      network.dispose();
    });

    test('dans le processus à part, pour la voix', () async {
      final events = await separateOnCard(folder);
      expect(events.last, isA<WorkFinished>());
      final trying = events.indexWhere((event) => event is TryingCard);
      // Once the instrumental is there.
      expect(trying, events.lastIndexWhere((e) => e is SegmentDone) + 1);
      final trial = events.whereType<CardTried>().single.trial;
      if (!canTell(trial)) return;
      expect(trial.error, isNull);
      expect(trial.isRight, isTrue);
      final onProcessor = instrumentalIn(folder);

      final trusted = await separateOnCard(folder, trusted: trial.card);
      expect(trusted.last, isA<WorkFinished>());
      expect(trusted.whereType<TryingCard>(), isEmpty);
      final onCard = instrumentalIn(folder);
      expect(onCard, hasLength(onProcessor.length));
      for (var i = 0; i < onCard.length; i++) {
        expect(onCard[i], closeTo(onProcessor[i], 1));
      }

      // The card was changed for another since.
      final other = await separateOnCard(folder, trusted: 'Une autre');
      expect(other.last, isA<WorkFinished>());
      expect(other.whereType<CardTried>().single.trial.card, trial.card);
    });

    test('dans le processus à part, pour les paroles', () async {
      final events = await transcribeOnCard(folder);
      expect(events.last, isA<WorkFinished>());
      // Once the lyrics are there.
      final trying = events.indexWhere((event) => event is TryingCard);
      expect(trying, events.indexWhere((event) => event is LyricsWritten) + 1);
      List<String> linesIn(List<WorkerEvent> events) => [
        for (final written in events.whereType<LyricsWritten>())
          for (final line in written.lyrics.lines) line.text,
      ];
      expect(linesIn(events), ['la vie']);
      final trial = events.whereType<CardTried>().single.trial;
      if (!canTell(trial)) return;
      expect(trial.error, isNull);
      expect(trial.isRight, isTrue);
      final trusted = await transcribeOnCard(folder, trusted: trial.card);
      expect(trusted.whereType<TryingCard>(), isEmpty);
      expect(linesIn(trusted), ['la vie']);
    });

    test('un module absent : dit une fois, et le travail est fait', () async {
      final absent = p.join(folder.path, 'absent.dll');
      final events = await separateOnCard(folder, module: absent);
      expect(events.last, isA<WorkFinished>());
      final trial = events.whereType<CardTried>().single.trial;
      expect((trial.card, trial.isRight), ('', false));
      expect(trial.error, isNotEmpty);
      final onProcessor = instrumentalIn(folder);

      // It was there before.
      final trusted = await separateOnCard(
        folder,
        trusted: 'Carte',
        module: absent,
      );
      expect(trusted.last, isA<WorkFinished>());
      expect(trusted.whereType<CardStopped>().single.message, isNotEmpty);
      expect(trusted.whereType<TryingCard>(), isEmpty);
      expect(instrumentalIn(folder), onProcessor);
    });
  });
}
