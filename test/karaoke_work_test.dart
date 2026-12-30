/// PC : le travail du karaoké autour du calcul — le processus à part, les
/// fichiers gardés, les modèles à télécharger, le moment de la bascule.
///
/// Le processus n'est essayé pour de vrai que si les bibliothèques sont
/// données par MUSYNC_ORT et MUSYNC_LIBMPV. MUSYNC_EXE désigne alors le
/// musync.exe qui fera les calculs, à la place de Dart.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/data/model_store.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:path/path.dart' as p;

import 'helpers/karaoke_fakes.dart';
import 'helpers/karaoke_worker_process.dart';
import 'helpers/tiny_tokenizer.dart';
import 'helpers/tiny_voice_model.dart';
import 'helpers/tiny_whisper.dart';
import 'helpers/tone.dart';

final String? _onnx = Platform.environment['MUSYNC_ORT'];
final String? _libmpv = Platform.environment['MUSYNC_LIBMPV'];

Song _song(String path, {int duration = 200000}) => Song(
  id: path.hashCode,
  title: path,
  artist: '',
  album: '',
  duration: duration,
  filePath: path,
);

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('karaoké '));
  tearDown(() => folder.deleteSync(recursive: true));

  group('quand passer à l’instrumental', () {
    // Segments of 7.8 s, one starting every 5.85 s: 41 for four minutes.
    const opened = InstrumentalOpened(length: 240 * 44100, segment: 343980);
    const at = Duration(seconds: 10);
    // The time that goes by, for what is under way.
    late DateTime now;
    setUp(() => now = DateTime(2026));
    RemovalProgress start({Duration? pace}) =>
        RemovalProgress(opened, pace: pace, now: () => now);
    RemovalProgress having(Iterable<int> segments, Duration took) {
      final progress = start();
      for (final index in segments) {
        progress.add(SegmentDone(index, took));
      }
      return progress;
    }

    RemovalProgress after(int count, Duration took) =>
        having(Iterable.generate(count), took);
    Duration seconds(double value) =>
        Duration(milliseconds: (value * 1000).round());

    test('dès que la voix est partie pour un moment', () {
      const fast = Duration(seconds: 2);
      expect(start().takesOverAt(Duration.zero), isFalse);
      expect(after(1, fast).takesOverAt(Duration.zero), isTrue);
      // Clear up to 13.65 s: not four seconds ahead.
      expect(after(2, fast).takesOverAt(at), isFalse);
      expect(after(3, fast).takesOverAt(at), isTrue);
    });

    test('pas avant de pouvoir attendre le passage suivant', () {
      // Clear up to 19.5 s. The next segment is done in time, but for what
      // the player reads in advance and some delay.
      const slow = Duration(seconds: 4);
      expect(after(3, slow).takesOverAt(seconds(13.4)), isTrue);
      expect(after(3, slow).takesOverAt(seconds(13.6)), isFalse);
      // Two at work: one is done every two seconds, but not on the dot.
      final together = start();
      for (var i = 0; i < 3; i++) {
        together.add(SegmentDone(i, const Duration(seconds: 2), next: slow));
      }
      expect(together.takesOverAt(seconds(13.4)), isTrue);
      expect(together.takesOverAt(seconds(13.6)), isFalse);
      expect(after(3, seconds(2)).takesOverAt(seconds(13.6)), isTrue);
    });

    test('tout de suite, sur un ordinateur plus lent que la musique', () {
      // Nothing better is to come before the voice is back.
      final slow = after(3, const Duration(seconds: 13));
      expect(slow.takesOverAt(at), isTrue);
      expect(slow.takesOverAt(seconds(15)), isTrue);
      expect(slow.takesOverAt(seconds(16)), isFalse);
    });

    test('et d’avance, quand la voix ne part que plus loin', () {
      // From 35.1 to 48.75 s.
      final further = having([6, 7], const Duration(seconds: 9));
      expect(further.takesOverAt(at), isTrue);
      expect(further.isGoneAt(at), isFalse);
      expect(further.isGoneAt(seconds(36)), isTrue);
      expect(further.isGoneAt(seconds(47)), isTrue);
      // About to be back: the player has read that far already.
      expect(further.isGoneAt(seconds(47.5)), isFalse);
      expect(further.takesOverAt(seconds(49)), isFalse);
    });

    test('la fin du morceau n’a rien à attendre', () {
      final end = having([40], const Duration(seconds: 9));
      expect(end.isGoneAt(seconds(239.5)), isTrue);
      expect(end.takesOverAt(seconds(239.5)), isTrue);
      expect(end.isGoneAt(seconds(241)), isFalse);
      final all = after(41, const Duration(seconds: 2));
      expect(all.isFinished, isTrue);
      expect(all.isGoneAt(Duration.zero), isTrue);
    });

    Duration? wait(
      RemovalProgress progress,
      Duration position, {
      bool playing = true,
      bool hasTakenOver = false,
    }) => progress.waitFrom(
      position,
      playing: playing,
      hasTakenOver: hasTakenOver,
    );

    test('l’allure de l’ordinateur est connue d’avance, ou devinée', () {
      Duration? before(Duration? pace) =>
          wait(start(pace: pace), Duration.zero);
      expect(before(null), const Duration(seconds: 2));
      expect(before(const Duration(seconds: 1)), const Duration(seconds: 1));
      // Too late for the first segment: the voice goes with the next one.
      expect(before(const Duration(seconds: 5)), seconds(5.85));
    });

    test('dit combien de temps attendre', () {
      const fast = Duration(seconds: 2);
      expect(wait(after(3, fast), at), Duration.zero);
      expect(wait(after(2, fast), at), fast);
      // From 29.25 s on, not to be too late once more.
      final slow = having([20], const Duration(seconds: 9));
      expect(wait(slow, at), seconds(19.25));
      // Paused, there is nothing to run after: twice as long as a segment
      // takes, since the first one is nearly over.
      expect(wait(slow, at, playing: false), const Duration(seconds: 18));
    });

    test('ou quand la voix repart, une fois l’instrumental joué', () {
      // From 0 to 13.65 s, then from 35.1 to 48.75 s.
      const pace = Duration(seconds: 20);
      final slow = having([0, 1, 6, 7], pace);
      expect(wait(slow, at, hasTakenOver: true), Duration.zero);
      expect(wait(slow, seconds(20), hasTakenOver: true), seconds(15.1));
      // Not enough is left of the first stretch to take over for it.
      expect(wait(slow, seconds(11)), seconds(24.1));
    });

    test('le compte à rebours avance pendant qu’un passage se fait', () {
      final slow = having([20], const Duration(seconds: 9));
      final before = wait(slow, at)!;
      now = now.add(const Duration(seconds: 5));
      final after = wait(slow, at + const Duration(seconds: 5))!;
      expect(before - after, const Duration(seconds: 5));
      // It is late: it will still come.
      now = now.add(const Duration(seconds: 6));
      expect(wait(slow, seconds(21))!.isNegative, isFalse);
    });

    test('rien à attendre quand la voix ne partira plus', () {
      final slow = start(pace: const Duration(seconds: 30));
      expect(wait(slow, seconds(236)), isNull);
    });

    test('le travail peut attendre s’il a pris assez d’avance', () {
      const fast = Duration(seconds: 2);
      const zero = Duration.zero;
      // Clear up to 25.35 s, four seconds of which are not to be used up.
      final ahead = after(4, fast);
      expect(ahead.canWait(at, const Duration(seconds: 11)), isTrue);
      expect(ahead.canWait(at, const Duration(seconds: 12)), isFalse);
      expect(ahead.canWait(zero, const Duration(seconds: 21)), isTrue);
      expect(after(2, fast).canWait(at, zero), isFalse);
      expect(after(3, fast).canWait(at, zero), isTrue);
      // It would not be caught up with.
      const slow = Duration(milliseconds: 4600);
      expect(after(12, slow).canWait(at, const Duration(seconds: 9)), isTrue);
      expect(after(12, slow).canWait(at, const Duration(seconds: 60)), isFalse);
      expect(after(41, slow).canWait(at, const Duration(minutes: 60)), isTrue);
      expect(ahead.pace, fast);
    });

    test('sait si l’ordinateur va plus vite que la musique', () {
      expect(start().keepsUp, isTrue);
      expect(after(1, seconds(4.6)).keepsUp, isTrue);
      // It would only just, as long as nothing else is to be done.
      expect(after(1, seconds(4.7)).keepsUp, isFalse);
    });

    test('un morceau plus court qu’un segment', () {
      final progress = RemovalProgress(
        const InstrumentalOpened(length: 44100, segment: 343980),
      );
      expect(progress.takesOverAt(Duration.zero), isFalse);
      progress.add(const SegmentDone(0, Duration(seconds: 2)));
      expect(progress.takesOverAt(Duration.zero), isTrue);
      expect(progress.isGoneAt(Duration.zero), isTrue);
      expect(progress.isFinished, isTrue);
    });
  });

  group('instrumentaux gardés', () {
    late InstrumentalCache cache;
    setUp(() => cache = InstrumentalCache(folder, limit: 2500));

    /// 1,000 bytes, listened to [age] days ago.
    void write(Song song, {int age = 0, bool finished = true}) {
      final files = cache.filesOf(song);
      files.instrumental.writeAsBytesSync(Uint8List(900));
      if (finished) {
        files.voice
          ..writeAsBytesSync(Uint8List(100))
          ..setLastModifiedSync(DateTime.now().subtract(Duration(days: age)));
      } else {
        files.original.writeAsBytesSync(Uint8List(100));
      }
    }

    final (a, b, c) = (
      _song('/musique/a.mp3'),
      _song('/musique/b.mp3'),
      _song('/musique/c.mp3'),
    );

    test('un autre enregistrement sous le même nom est un autre morceau', () {
      write(a);
      expect(cache.has(a), isTrue);
      expect(cache.has(_song(a.filePath, duration: 200400)), isTrue);
      expect(cache.has(_song(a.filePath, duration: 260000)), isFalse);
      expect(cache.has(b), isFalse);
    });

    test('un travail interrompu ne laisse rien', () {
      write(a);
      write(b, finished: false);
      cache.removeUnfinished();
      expect(cache.has(a), isTrue);
      expect(cache.size, 1000);
    });

    test('les plus anciens s’en vont, jamais celui qu’on écoute', () {
      write(a, age: 3);
      write(b, age: 2);
      write(c, age: 1);
      cache.trim(kept: [a]);
      expect(
        [
          for (final song in [a, b, c]) cache.has(song),
        ],
        [true, false, true],
      );
      write(b, age: 1);
      cache
        ..touch(a)
        ..trim();
      expect(cache.has(a), isTrue);
      expect(cache.size, lessThanOrEqualTo(2500));
    });

    test('suivent un fichier renommé', () {
      write(a);
      write(b);
      cache.movePath(a.filePath, '/ailleurs/à moi.mp3');
      expect(cache.has(a), isFalse);
      expect(cache.has(b), isTrue);
      expect(cache.has(_song('/ailleurs/à moi.mp3')), isTrue);
      cache.remove(b);
      expect(cache.has(b), isFalse);
      cache.clear();
      expect(cache.size, 0);
    });
  });

  group('téléchargement d’un modèle', () {
    final bytes = Uint8List.fromList(List.generate(300000, (i) => i * i % 251));
    late HttpServer server;
    late List<String?> ranges;
    late ModelStore store;

    /// What the server does with each request, in turn; the last one goes on.
    late List<Future<void> Function(HttpRequest request, int from)> answers;
    late int cuts;

    Future<void> download(
      KaraokeModel model, {
      void Function(int received)? onProgress,
      Future<void>? cancelled,
    }) => store.download(
      model,
      onProgress: onProgress ?? (_) {},
      onCut: () => cuts++,
      cancelled: cancelled ?? Completer<void>().future,
    );

    Future<void> send(HttpRequest request, int from) async {
      request.response
        ..statusCode = from > 0 ? 206 : 200
        ..contentLength = bytes.length - from
        ..add(Uint8List.sublistView(bytes, from));
      await request.response.close();
    }

    /// Hangs up after [count] bytes.
    Future<void> Function(HttpRequest, int) cutAfter(int count) =>
        (request, from) async {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.write(
            'HTTP/1.1 ${from > 0 ? 206 : 200} OK\r\n'
            'Content-Length: ${bytes.length - from}\r\n\r\n',
          );
          socket.add(Uint8List.sublistView(bytes, from, from + count));
          await socket.flush();
          socket.destroy();
        };

    KaraokeModel model({String? sha}) => KaraokeModel('essai', [
      ModelFile(
        'un.onnx',
        url: 'http://127.0.0.1:${server.port}/un',
        size: bytes.length,
        sha256: sha ?? '${sha256.convert(bytes)}',
      ),
    ]);

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      ranges = [];
      answers = [send];
      cuts = 0;
      server.listen((request) {
        final range = request.headers.value('range');
        ranges.add(range);
        final from = int.parse(
          RegExp(r'\d+').firstMatch(range ?? '0')!.group(0)!,
        );
        final answer = answers.length > 1 ? answers.removeAt(0) : answers[0];
        unawaited(answer(request, from).catchError((Object _) {}));
      });
      store = ModelStore(
        folder,
        http.Client(),
        stall: const Duration(milliseconds: 400),
        pause: const Duration(milliseconds: 10),
      );
    });
    tearDown(() => server.close(force: true));

    test('reprend où il a été coupé, et le contrôle', () async {
      answers = [cutAfter(100000), cutAfter(50000), send];
      final progress = <int>[];
      await download(model(), onProgress: progress.add);
      expect(store.has(model()), isTrue);
      expect(
        File(store.pathOf(model(), model().files.single)).readAsBytesSync(),
        bytes,
      );
      expect(ranges, [null, 'bytes=100000-', 'bytes=150000-']);
      expect(progress.last, bytes.length);
      expect(cuts, 2);
      expect(await store.verify(model()), isTrue);
    });

    test('une connexion absente est attendue, sans limite', () async {
      Future<void> silence(HttpRequest request, int from) =>
          Completer<void>().future;
      answers = [
        cutAfter(100000),
        silence,
        for (var i = 0; i < 5; i++) cutAfter(0),
        send,
      ];
      await download(model());
      expect(ranges, hasLength(8));
      expect(cuts, 7);
      expect(store.has(model()), isTrue);
    });

    test('un serveur qui refuse est relancé, puis abandonné', () async {
      Future<void> refuse(HttpRequest request, int from) async {
        request.response.statusCode = 503;
        await request.response.close();
      }

      Future<void> giveNothing(HttpRequest request, int from) =>
          request.response.close();
      answers = [refuse, giveNothing, cutAfter(1000), refuse];
      await expectLater(
        download(model()),
        throwsA(isA<ModelDownloadException>()),
      );
      // What came in between gave it another chance.
      expect(ranges, hasLength(3 + 4));
      expect(cuts, 1);
      expect(store.has(model()), isFalse);

      ranges.clear();
      answers = [giveNothing];
      await expectLater(
        download(model()),
        throwsA(isA<ModelDownloadException>()),
      );
      expect(ranges, hasLength(4));
    });

    test('un fichier qui n’est pas le bon n’est pas gardé', () async {
      final other = model(sha: '0' * 64);
      await expectLater(
        download(other),
        throwsA(isA<ModelDownloadException>()),
      );
      expect(store.has(other), isFalse);
      expect(folder.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('annulé, il garde ce qu’il a pour la suite', () async {
      final cancel = Completer<void>();
      answers = [
        (request, from) async {
          request.response
            ..contentLength = bytes.length
            ..add(Uint8List.sublistView(bytes, 0, 120000));
          await request.response.flush();
        },
        send,
      ];
      await expectLater(
        download(
          model(),
          onProgress: (received) {
            if (received == 120000 && !cancel.isCompleted) cancel.complete();
          },
          cancelled: cancel.future,
        ),
        throwsA(isA<http.RequestAbortedException>()),
      );
      await download(model());
      expect(ranges, [null, 'bytes=120000-']);
      expect(store.has(model()), isTrue);
    });

    test('abîmé sur le disque, il est à reprendre', () async {
      await download(model());
      final file = File(store.pathOf(model(), model().files.single));
      file.writeAsBytesSync(Uint8List(bytes.length));
      expect(await store.verify(model()), isFalse);
      expect(store.has(model()), isFalse);
      await store.delete(model());
      expect(folder.listSync(), isEmpty);
    });
  });

  group('processus à part', () {
    test('un processus qui s’éteint est une panne', () async {
      final process = await KaraokeProcess.start(
        () => Platform.isWindows
            ? Process.start('cmd', ['/c', 'exit 3'])
            : Process.start('sh', ['-c', 'echo oups >&2; exit 3']),
        const RemoveVoiceJob(
          onnxRuntime: '',
          model: '',
          libmpv: '',
          song: '',
          folder: '',
          name: '',
        ),
      );
      final events = await process.events.toList();
      final failure = events.single as WorkFailed;
      expect(failure.cause, WorkFailure.other);
      expect(failure.message, contains('code 3'));
      process.tell(
        ListeningPosition(Duration.zero, DateTime.now(), playing: true),
      );
      await process.stop();
    });

    group('avec une carte graphique', () {
      const card = CardUse(module: 'carte.dll');
      const patience = Duration(milliseconds: 240);

      Future<(FakeWorker, List<WorkerEvent>)> start({CardUse? card}) async {
        final worker = FakeWorker();
        final process = await KaraokeProcess.start(
          () async => worker,
          RemoveVoiceJob(
            onnxRuntime: '',
            card: card,
            model: '',
            libmpv: '',
            song: '',
            folder: '',
            name: '',
          ),
          patience: patience,
        );
        final events = <WorkerEvent>[];
        process.events.listen(events.add);
        addTearDown(process.stop);
        return (worker, events);
      }

      test('un processus qui ne répond plus est arrêté', () async {
        final (worker, events) = await start(card: card);
        // Slow, but at work.
        for (var i = 0; i < 4; i++) {
          await Future<void>.delayed(patience ~/ 2);
          worker.say(SegmentDone(i, patience ~/ 2));
        }
        await Future<void>.delayed(patience ~/ 2);
        expect(worker.isRunning, isTrue);
        expect(events, hasLength(4));

        await Future<void>.delayed(patience);
        expect(worker.isRunning, isFalse);
        expect((events.last as WorkFailed).cause, WorkFailure.stuck);
      });

      test('sans elle, il a tout son temps', () async {
        final (worker, events) = await start();
        await Future<void>.delayed(patience * 2);
        expect(worker.isRunning, isTrue);
        expect(events, isEmpty);
      });
    });

    test('la demande de paroles arrive entière', () {
      const brief = LyricsBrief(
        isPrecise: true,
        encoder: 'e',
        decoder: 'd',
        vocabulary: 'm',
        known: ['Raha « mbola »', 'velona'],
        language: 'mg',
      );
      void expectWhole(LyricsBrief? copy) {
        expect(copy!.toJson(), brief.toJson());
        expect(copy.known, brief.known);
        expect((copy.isPrecise, copy.language), (true, 'mg'));
      }

      const job = WriteLyricsJob(
        onnxRuntime: r'C:\Musync\onnxruntime.dll',
        lyrics: brief,
        voice: r'C:\Été\voix.wav',
      );
      final copy = WorkerJob.decode(job.encode()) as WriteLyricsJob;
      expect(copy.encode(), job.encode());
      expectWhole(copy.lyrics);

      // Along with the voice, from the start or later on.
      RemoveVoiceJob voiceJob({LyricsBrief? lyrics}) => RemoveVoiceJob(
        onnxRuntime: '',
        model: 'm',
        libmpv: 'l',
        song: 's',
        folder: 'f',
        name: 'n',
        lyrics: lyrics,
      );
      RemoveVoiceJob copyOf(RemoveVoiceJob job) =>
          WorkerJob.decode(job.encode()) as RemoveVoiceJob;
      expectWhole(copyOf(voiceJob(lyrics: brief)).lyrics);
      expect(copyOf(voiceJob()).lyrics, isNull);
      LyricsBrief? told(LyricsBrief? brief) => (WorkerOrder.decode(
        LyricsOrder(brief).encode(),
      ) as LyricsOrder).brief;
      expectWhole(told(brief));
      expect(told(null), isNull);
      final position = ListeningPosition(
        const Duration(seconds: 3),
        DateTime(2026),
        playing: true,
      );
      expect(
        WorkerOrder.decode(position.encode()),
        isA<ListeningPosition>()
            .having((it) => it.position, 'position', position.position)
            .having((it) => it.when, 'when', position.when)
            .having((it) => it.playing, 'playing', isTrue),
      );
    });

    test('ce qu’il dit des paroles aussi', () {
      const lyrics = WrittenLyrics(
        [
          SungLine('Oh', [SungWord('Oh', 1, 2)]),
        ],
        language: 'fr',
        isKnown: false,
      );
      final draft = WorkerEvent.decode(const LyricsDrafted(lyrics).encode());
      expect((draft! as LyricsDrafted).lyrics.lines.single.text, 'Oh');
      const missed = LyricsMissed(WorkFailure.language, 'mg ?');
      final copy = WorkerEvent.decode(missed.encode())! as LyricsMissed;
      expect((copy.cause, copy.message), (missed.cause, missed.message));
    });

    final skipped = _onnx == null || _libmpv == null
        ? 'sans MUSYNC_ORT ni MUSYNC_LIBMPV'
        : null;

    /// 25 seconds of two notes, one per side.
    File song() {
      const length = 25 * 44100;
      final file = File(p.join(folder.path, 'été à deux.wav'));
      final samples = Int16List(2 * length);
      for (var i = 0; i < length; i++) {
        samples[2 * i] = (9000 * math.sin(i * 0.05)).round();
        samples[2 * i + 1] = (6000 * math.sin(i * 0.031)).round();
      }
      PcmFile.create(file, channels: 2, rate: 44100, length: length)
        ..write(0, samples)
        ..close();
      return file;
    }

    RemoveVoiceJob job(String song) => RemoveVoiceJob(
      onnxRuntime: _onnx!,
      model: p.join(folder.path, 'modele.onnx'),
      libmpv: _libmpv!,
      song: song,
      folder: folder.path,
      name: 'essai',
    );

    test('enlève la voix, là où on écoute d’abord', () async {
      File(p.join(folder.path, 'modele.onnx')).writeAsBytesSync(tinyVoiceModel);
      final process = await KaraokeProcess.start(
        startKaraokeWorker,
        job(song().path),
      );
      process.tell(
        ListeningPosition(
          const Duration(seconds: 13),
          DateTime.now(),
          playing: false,
        ),
      );
      final events = await process.events.toList();
      await process.stop();
      expect(events.last, isA<WorkFinished>());
      final opened = events.first as InstrumentalOpened;
      expect(opened.length, 25 * 44100);
      expect(
        [for (final done in events.whereType<SegmentDone>()) done.index],
        // Thirteen seconds, the time of a segment, and what the player reads
        // ahead: the third segment.
        [2, 3, 0, 1],
      );

      final files = InstrumentalFiles(folder.path, 'essai');
      final original = PcmFile.open(song());
      final instrumental = PcmFile.open(files.instrumental);
      final all = original.read(0, original.length);
      final rest = instrumental.read(0, instrumental.length);
      expect(rest, hasLength(all.length));
      var worst = 0.0;
      for (var i = 0; i < all.length; i++) {
        worst = math.max(worst, (rest[i] - all[i] * 0.75).abs());
      }
      expect(worst, lessThan(3));
      final voice = PcmFile.open(files.voice);
      expect((voice.rate, voice.channels), (16000, 1));
      expect(voice.length, 25 * 16000);
      for (final file in [original, instrumental, voice]) {
        file.close();
      }
      expect(files.original.existsSync(), isFalse);
      expect(files.voiceInProgress.existsSync(), isFalse);
    }, skip: skipped);

    test('dit ce qui ne va pas', () async {
      Future<WorkFailed> failureOf(RemoveVoiceJob job) async {
        final process = await KaraokeProcess.start(startKaraokeWorker, job);
        final events = await process.events.toList();
        await process.stop();
        return events.last as WorkFailed;
      }

      final model = File(p.join(folder.path, 'modele.onnx'))
        ..writeAsStringSync('pas un modèle');
      final music = song().path;
      expect((await failureOf(job(music))).cause, WorkFailure.model);
      model.writeAsBytesSync(tinyVoiceModel);
      expect(
        (await failureOf(job(p.join(folder.path, 'absent.mp3')))).cause,
        WorkFailure.song,
      );
    }, skip: skipped);

    group('écrit les paroles', () {
      late File voice;
      setUp(() {
        for (final (name, bytes) in [
          ('encodeur.onnx', tinyWhisperEncoder),
          ('decodeur.onnx', tinyWhisperDecoder),
          ('mots.json', utf8.encode(tinyTokenizer())),
        ]) {
          File(p.join(folder.path, name)).writeAsBytesSync(bytes);
        }
        voice = File(p.join(folder.path, 'été.voice.wav'));
      });

      LyricsBrief brief({List<String>? known, String? language}) => LyricsBrief(
        isPrecise: false,
        encoder: p.join(folder.path, 'encodeur.onnx'),
        decoder: p.join(folder.path, 'decodeur.onnx'),
        vocabulary: p.join(folder.path, 'mots.json'),
        known: known,
        language: language,
      );

      Future<List<WorkerEvent>> write({List<String>? known}) async {
        final process = await KaraokeProcess.start(
          startKaraokeWorker,
          WriteLyricsJob(
            onnxRuntime: _onnx!,
            lyrics: brief(known: known),
            voice: voice.path,
          ),
        );
        final events = await process.events.toList();
        await process.stop();
        return events;
      }

      WrittenLyrics lyricsIn(List<WorkerEvent> events) {
        expect(events.last, isA<WorkFinished>());
        final shares = [
          for (final event in events.whereType<LyricsProgress>()) event.share,
        ];
        expect(shares, [...shares]..sort());
        expect(shares.last, 1);
        return events.whereType<LyricsWritten>().single.lyrics;
      }

      test('de ce qu’il entend', () async {
        toneIn(voice, 6, [(1, 5)]).close();
        final lyrics = lyricsIn(await write());
        expect((lyrics.language, lyrics.isKnown), ('mg', false));
        expect([for (final line in lyrics.lines) line.text], ['la vie']);
        // The passage begins a little before the voice, at 0.6 s.
        final words = lyrics.lines.single.words;
        expect([for (final word in words) word.text], ['la', 'vie']);
        expect(words.first.start, closeTo(1.1, 0.2));
        expect(words.last.start, closeTo(2.1, 0.2));
        expect(words.last.end, closeTo(3.1, 0.2));
      }, skip: skipped);

      test('de celles qu’on lui donne, ligne par ligne', () async {
        toneIn(voice, 6, [(1, 5)]).close();
        final lyrics = lyricsIn(await write(known: ['la', 'vie']));
        expect((lyrics.language, lyrics.isKnown), ('mg', true));
        expect([for (final line in lyrics.lines) line.text], ['la', 'vie']);
        expect(lyrics.lines.last.words.single.start, closeTo(2.1, 0.2));
      }, skip: skipped);

      test('ou dit pourquoi il n’y en a pas', () async {
        toneIn(voice, 6, const []).close();
        expect((await write()).single, isA<WorkFailed>());
        expect(
          ((await write()).single as WorkFailed).cause,
          WorkFailure.silence,
        );
        toneIn(voice, 6, [(1, 5)]).close();
        final words = File(p.join(folder.path, 'mots.json'))
          ..writeAsStringSync('abîmé');
        expect(((await write()).last as WorkFailed).cause, WorkFailure.model);
        words.deleteSync();
        expect(((await write()).last as WorkFailed).cause, WorkFailure.model);
      }, skip: skipped);
    });

    test('s’arrête quand Musync se ferme', () async {
      File(p.join(folder.path, 'modele.onnx')).writeAsBytesSync(tinyVoiceModel);
      final process = await startKaraokeWorker();
      process.stdin.writeln(job(song().path).encode());
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      await process.stdin.close();
      expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);
    }, skip: skipped);
  });
}
