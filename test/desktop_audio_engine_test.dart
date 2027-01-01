/// PC : la lecture avec le vrai moteur (libmpv), sans carte son.
///
/// Le chemin de sa bibliothèque vient de MUSYNC_LIBMPV ; sans elle, seules
/// les règles pures sont vérifiées.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_media_kit/mediakit_player.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    show JustAudioPlatform;
import 'package:media_kit/media_kit.dart' show NativePlayer;
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

final String? _library = Platform.environment['MUSYNC_LIBMPV'];

/// A silent mono WAV: its length tells which file is really playing.
Uint8List _wav(int milliseconds) {
  const rate = 8000;
  final size = rate * milliseconds ~/ 1000 * 2;
  final bytes = ByteData(44 + size);
  void text(int at, String value) {
    for (final (i, unit) in value.codeUnits.indexed) {
      bytes.setUint8(at + i, unit);
    }
  }

  text(0, 'RIFF');
  bytes.setUint32(4, 36 + size, Endian.little);
  text(8, 'WAVEfmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, rate, Endian.little);
  bytes.setUint32(28, rate * 2, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  text(36, 'data');
  bytes.setUint32(40, size, Endian.little);
  return bytes.buffer.asUint8List();
}

/// Plays the queue in the order it is told, not a random one.
class _FixedOrder extends ShuffleOrder {
  _FixedOrder(this.indices);

  bool _filled = false;

  @override
  final List<int> indices;

  @override
  void shuffle({int? initialIndex}) {}

  @override
  void insert(int index, int count) {
    // The children it was made for are announced first.
    if (!_filled) {
      _filled = true;
    } else {
      for (final (i, value) in [...indices].indexed) {
        if (value >= index) indices[i] = value + count;
      }
      indices.addAll([for (var i = 0; i < count; i++) index + i]);
    }
  }

  @override
  void removeRange(int start, int end) {
    final kept = [
      for (final i in indices)
        if (i < start) i else if (i >= end) i - (end - start),
    ];
    indices
      ..clear()
      ..addAll(kept);
  }

  @override
  void clear() => indices.clear();
}

void main() {
  group('règles', () {
    test('sans sortie audio, le morceau n’est pas accusé', () {
      const failure = PlaybackFailure(
        song: null,
        missingFile: false,
        canSkip: false,
        noOutput: true,
      );
      expect(failure.message, startsWith('Aucune sortie audio'));
    });

    test('le volume linéaire devient le cube de mpv', () {
      expect(MediaKitPlayer.mpvVolume(0), 0);
      expect(MediaKitPlayer.mpvVolume(0.125), closeTo(50, 0.001));
      expect(MediaKitPlayer.mpvVolume(1), 100);
    });

    test('un .lrc illisible ou une trame abîmée ne sont pas une panne', () {
      for (final error in [
        r'Can not open external file \\?\C:\Music\a.lrc.',
        'Error decoding audio.',
        "Cannot open file 'b.mp3': No such file or directory",
      ]) {
        expect(MediaKitPlayer.failedPath(error), isNull);
        expect(MediaKitPlayer.isUnreadableFile(error), isFalse);
      }
      expect(
        MediaKitPlayer.failedPath(r'Failed to open \\?\C:\M\a. b.mp3.'),
        r'\\?\C:\M\a. b.mp3',
      );
    });

    test('un chemin Windows prend la forme que mpv attend', () {
      const expected = r'\\?\C:\Mes musiques\été.mp3';
      expect(MediaKitPlayer.mpvPath('C:/Mes musiques/été.mp3'), expected);
      expect(MediaKitPlayer.mpvPath(r'C:\Mes musiques\été.mp3'), expected);
      expect(MediaKitPlayer.mpvPath(r'\\nas\son\a.mp3'), r'\\nas\son\a.mp3');
      expect(MediaKitPlayer.mpvPath('/home/é/a.mp3'), '/home/é/a.mp3');
    });
  });

  group('vrai moteur', skip: _library == null ? 'sans libmpv' : null, () {
    late Directory folder;
    late AudioPlayer player;
    late List<Object> errors;

    setUpAll(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      NativePlayer.test = true;
      JustAudioMediaKit.prefetchPlaylist = true;
      JustAudioMediaKit.pitch = false;
      JustAudioMediaKit.ensureInitialized(libmpv: _library);
      folder = Directory.systemTemp.createTempSync('musync été ');
      // été 0 lasts 1.0 s, été 1 1.1 s, and so on.
      for (final i in [0, 1, 2, 3, 4, 5, 20, 21]) {
        File(
          '${folder.path}/été $i.wav',
        ).writeAsBytesSync(_wav(1000 + i * 100));
      }
      File('${folder.path}/été 0.lrc').writeAsStringSync('[00:00.10]Une\n');
      File('${folder.path}/cassé.mp3').writeAsStringSync('rien à lire ici');
    });
    tearDownAll(() async {
      // Windows keeps a file mpv has just closed for a moment.
      for (var left = 20; left > 0; left--) {
        try {
          return folder.deleteSync(recursive: true);
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
    });
    setUp(() {
      errors = [];
      player = AudioPlayer();
      player.playbackEventStream.listen((_) {}, onError: errors.add);
    });
    tearDown(() => player.dispose());

    AudioSource file(String name) =>
        AudioSource.file('${folder.path}${Platform.pathSeparator}$name');
    List<AudioSource> songs(List<int> numbers) => [
      for (final i in numbers) file('été $i.wav'),
    ];
    // What the engine says, not what just_audio works out from the clock.
    int position() => player.playbackEvent.updatePosition.inMilliseconds;
    Duration lengthOf(int i) => Duration(milliseconds: 1000 + i * 100);

    Future<void> until(bool Function() done, String what) async {
      for (var i = 0; i < 400; i++) {
        if (done()) return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail(
        'jamais : $what (index ${player.currentIndex}, durée '
        '${player.duration}, ${player.processingState}, ${position()} ms)',
      );
    }

    Future<void> plays(int index, int song) => until(
      () =>
          player.currentIndex == index &&
          player.duration == lengthOf(song) &&
          position() > 60,
      'le morceau $song à la place $index',
    );

    test('un .lrc à côté : le morceau joue, puis le suivant', () async {
      unawaited(player.play());
      await player.setAudioSource(
        ConcatenatingAudioSource(children: songs([0, 1])),
      );
      await plays(0, 0);
      await plays(1, 1);
      await until(
        () => player.processingState == ProcessingState.completed,
        'la fin de la file',
      );
      // From the start again, once it has ended.
      await player.seek(Duration.zero, index: 0);
      await plays(0, 0);
      expect(errors, isEmpty);
    });

    test('un suivant manquant ou illisible est signalé et sauté', () async {
      unawaited(player.play());
      await player.setAudioSource(
        ConcatenatingAudioSource(
          children: [
            ...songs([1]),
            file('absent.mp3'),
            file('cassé.mp3'),
            ...songs([2]),
          ],
        ),
      );
      await plays(0, 1);
      expect(errors, isEmpty, reason: 'le morceau en cours n’y est pour rien');
      await plays(3, 2);
      final failed = [
        for (final error in errors)
          ((error as PlatformException).details as Map)['index'],
      ];
      expect(failed, [1, 2]);
    });

    test('le dernier manquant : la file se termine, puis repart', () async {
      unawaited(player.play());
      await player.setAudioSource(
        ConcatenatingAudioSource(
          children: [
            ...songs([1]),
            file('absent.mp3'),
          ],
        ),
      );
      await until(
        () => player.processingState == ProcessingState.completed,
        'la fin de la file',
      );
      expect(errors, hasLength(1));
      await player.seek(Duration.zero, index: 0);
      await plays(0, 1);
    });

    for (final bad in ['absent.mp3', 'cassé.mp3']) {
      test('$bad demandé : une erreur, pas une attente sans fin', () async {
        final loading = player.setAudioSource(
          ConcatenatingAudioSource(
            children: [
              file(bad),
              ...songs([1]),
            ],
          ),
        );
        await expectLater(
          loading.timeout(const Duration(seconds: 5)),
          throwsA(isA<PlayerException>()),
        );
        // And the next choice plays.
        unawaited(player.play());
        await player.setAudioSource(
          ConcatenatingAudioSource(children: songs([2])),
        );
        await plays(0, 2);
      });
    }

    group('le son d’un autre fichier', () {
      Future<void> hears(String name) async {
        final bridge = JustAudioPlatform.instance as JustAudioMediaKit;
        await until(() {
          final heard = bridge.players.single.soundFile;
          return name.isEmpty ? heard.isEmpty : heard.endsWith(name);
        }, 'le son « $name »');
      }

      tearDown(() => JustAudioMediaKit.soundOf = null);

      test('dès la première note, et pour ce morceau seulement', () async {
        final asked = <String>[];
        JustAudioMediaKit.soundOf = (path) {
          asked.add(path);
          return path.endsWith('été 4.wav')
              ? '${folder.path}${Platform.pathSeparator}été 5.wav'
              : null;
        };
        unawaited(player.play());
        await player.setAudioSource(
          ConcatenatingAudioSource(children: songs([4, 1])),
        );
        await plays(0, 4);
        expect(asked.first, '${folder.path}${Platform.pathSeparator}été 4.wav');
        await hears('été 5.wav');
        await plays(1, 1);
        await hears('');
        await player.seekToPrevious();
        await plays(0, 4);
        await hears('été 5.wav');
        expect(errors, isEmpty);
      });

      test('mis puis enlevé en pleine lecture, sans reprise', () async {
        unawaited(player.play());
        await player.setAudioSource(
          ConcatenatingAudioSource(children: songs([20])),
        );
        await plays(0, 20);
        await hears('');
        // Taking a sound up again used to go back to where it had been left.
        for (var turn = 0; turn < 3; turn++) {
          for (final name in ['été 21.wav', '']) {
            final (before, watch) = (position(), Stopwatch()..start());
            JustAudioMediaKit.soundOf = name.isEmpty
                ? null
                : (_) => '${folder.path}${Platform.pathSeparator}$name';
            JustAudioMediaKit.soundChanged();
            await hears(name);
            await Future<void>.delayed(const Duration(milliseconds: 300));
            expect(
              position(),
              closeTo(before + watch.elapsedMilliseconds, 120),
            );
          }
        }
        expect(player.duration, lengthOf(20));
        await until(
          () => player.processingState == ProcessingState.completed,
          'la fin du morceau',
        );
        expect(errors, isEmpty);
      });

      test('demandé pendant que le morceau s’ouvre', () async {
        final loading = player.setAudioSource(
          ConcatenatingAudioSource(children: songs([4])),
        );
        JustAudioMediaKit.soundOf = (_) =>
            '${folder.path}${Platform.pathSeparator}été 5.wav';
        JustAudioMediaKit.soundChanged();
        await loading;
        await hears('été 5.wav');
      });
    });

    group('la hauteur d’un morceau', () {
      double pitch() => (JustAudioPlatform.instance as JustAudioMediaKit)
          .players
          .single
          .pitch;

      tearDown(() => JustAudioMediaKit.pitchOf = null);

      test('dès la première note, et pour ce morceau seulement', () async {
        final asked = <String>[];
        JustAudioMediaKit.pitchOf = (path) {
          asked.add(path);
          return path.endsWith('été 4.wav') ? 1.25 : 1;
        };
        unawaited(player.play());
        await player.setAudioSource(
          ConcatenatingAudioSource(children: songs([4, 1])),
        );
        await plays(0, 4);
        expect(asked.first, '${folder.path}${Platform.pathSeparator}été 4.wav');
        expect(pitch(), 1.25);
        await plays(1, 1);
        expect(pitch(), 1);
        await player.seekToPrevious();
        await plays(0, 4);
        expect(pitch(), 1.25);
        expect(errors, isEmpty);
      });

      test('changée en pleine lecture, le temps ne change pas', () async {
        unawaited(player.play());
        await player.setAudioSource(
          ConcatenatingAudioSource(children: songs([21])),
        );
        await plays(0, 21);
        await until(() => position() > 300, 'une position avancée');
        for (final wanted in [1.5, 1.0]) {
          JustAudioMediaKit.pitchOf = (_) => wanted;
          JustAudioMediaKit.soundChanged();
          expect(pitch(), wanted);
          // The moment of the change is a slight jolt.
          await Future<void>.delayed(const Duration(milliseconds: 250));
          final (before, watch) = (position(), Stopwatch()..start());
          await Future<void>.delayed(const Duration(milliseconds: 900));
          expect(position(), closeTo(before + watch.elapsedMilliseconds, 120));
        }
        await until(
          () => player.processingState == ProcessingState.completed,
          'la fin du morceau',
        );
        expect(errors, isEmpty);
      });
    });

    test('en pause : prêt à la place demandée, et y reste', () async {
      final duration = await player
          .setAudioSource(
            ConcatenatingAudioSource(children: songs([3, 5])),
            initialIndex: 1,
            initialPosition: const Duration(milliseconds: 700),
          )
          .timeout(const Duration(seconds: 5));
      expect(duration, lengthOf(5));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(position(), closeTo(700, 60));
      await player.seek(Duration.zero, index: 0);
      await until(() => player.duration == lengthOf(3), 'le morceau 3 chargé');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(position(), lessThan(60), reason: 'toujours en pause');
      unawaited(player.play());
      await plays(0, 3);
      await player.pause();
      final paused = position();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(position(), closeTo(paused, 80));
    });

    test('aléatoire : l’ordre voulu, sous les bons numéros', () async {
      unawaited(player.play());
      await player.setAudioSource(
        ConcatenatingAudioSource(
          children: songs([0, 1, 2, 3]),
          shuffleOrder: _FixedOrder([2, 0, 3, 1]),
        ),
        initialIndex: 2,
      );
      await plays(2, 2);
      final before = position();
      await player.shuffle();
      await player.setShuffleModeEnabled(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(player.currentIndex, 2);
      expect(position(), greaterThanOrEqualTo(before), reason: 'sans reprise');
      await plays(0, 0);
      await plays(3, 3);
      await player.setShuffleModeEnabled(false);
      await player.seekToPrevious();
      await plays(2, 2);
      expect(errors, isEmpty);
    });

    test('file modifiée pendant la lecture', () async {
      final queue = ConcatenatingAudioSource(children: songs([0, 5, 1]));
      unawaited(player.play());
      await player.setAudioSource(queue, initialIndex: 1);
      await plays(1, 5);
      final before = position();
      await queue.move(1, 0); // 5 0 1
      await queue.insert(1, file('été 2.wav')); // 5 2 0 1
      await queue.removeAt(3); // 5 2 0
      await queue.move(2, 1); // 5 0 2
      await queue.insertAll(0, songs([3, 4])); // 3 4 5 0 2
      await plays(2, 5);
      expect(position(), greaterThanOrEqualTo(before), reason: 'sans reprise');
      await plays(3, 0);
      await plays(4, 2);
      expect(errors, isEmpty);
    });

    test('le morceau en cours retiré : son voisin prend la suite', () async {
      final queue = ConcatenatingAudioSource(children: songs([0, 5, 1]));
      unawaited(player.play());
      await player.setAudioSource(queue, initialIndex: 1);
      await plays(1, 5);
      await player.seek(Duration.zero, index: 2);
      await queue.removeAt(1);
      await plays(1, 1);
      await queue.removeAt(1);
      await plays(0, 0);
    });

    /// Musync's own player, on the real engine.
    AudioPlayerService startMusync() {
      debugIsDesktopOverride = true;
      addTearDown(() => debugIsDesktopOverride = null);
      SharedPreferences.setMockInitialValues({});
      final service = AudioPlayerService();
      addTearDown(service.dispose);
      return service;
    }

    Song song(int id, String name) => Song(
      id: id,
      title: name,
      artist: 'Artiste',
      album: 'Album',
      filePath: '${folder.path}${Platform.pathSeparator}$name',
      duration: 1100,
    );

    test('Musync annonce les morceaux à venir dès qu’ils changent', () async {
      final service = startMusync();
      var told = const <Song>[];
      service.songsToComeStream.listen((songs) => told = songs);
      final queue = [for (var i = 0; i < 4; i++) song(i, 'été $i.wav')];
      Future<void> come(List<int> expected, String why, {int? next}) async {
        List<int> ids(List<Song> songs) => [for (final song in songs) song.id];
        await until(() => listEquals(ids(told), expected), '$expected : $why');
        expect(ids(service.songsToCome), expected, reason: why);
        expect(service.nextSong?.id, next ?? expected.firstOrNull, reason: why);
      }

      await service.playSong(queue[1], queue: queue, index: 1);
      await service.pause();
      await come([2, 3], 'la file');
      await service.playNext(queue[0]);
      await come([0, 2, 3], 'lire ensuite');
      await service.reorderQueue(3, 1); // 1 3 0 2
      await come([3, 0, 2], 'file réordonnée');
      await service.reorderQueue(2, 3); // 1 3 2 0
      await come([3, 2, 0], 'la suite seule réordonnée');
      await service.removeFromQueue(1);
      await come([2, 0], 'suivant retiré');
      await service.removeFromQueue(1);
      await service.removeFromQueue(1);
      await come([], 'fin de la file');
      await service.cycleRepeatMode();
      await come([], 'la file répétée, d’un seul morceau', next: 1);
      await service.addToQueue([queue[2], queue[3]]);
      await service.next();
      await come([3, 1], 'la file répétée : ceux d’avant reviennent');
      await service.cycleRepeatMode();
      await come([3], 'un seul morceau répété', next: 2);
    });

    test(
      'Musync annonce les morceaux à venir dans l’ordre aléatoire',
      () async {
        final service = startMusync();
        final queue = [for (var i = 0; i < 4; i++) song(i, 'été $i.wav')];
        await service.playSong(queue[1], queue: queue, index: 1);
        await service.pause();
        await service.toggleShuffle();
        final played = <Song>[service.currentSong!];
        while (service.songsToCome.isNotEmpty) {
          final toCome = service.songsToCome;
          expect(service.nextSong, toCome.first);
          expect({...played, ...toCome}, queue.toSet());
          await service.next();
          await until(() => service.currentSong == toCome.first, 'le suivant');
          expect(service.songsToCome, toCome.skip(1));
          played.add(toCome.first);
        }
        expect(played, hasLength(4));
      },
    );

    test('Musync nomme le morceau manquant, pas celui qui joue', () async {
      final service = startMusync();
      final failures = <PlaybackFailure>[];
      service.playbackFailures.listen(failures.add);
      final queue = [
        song(1, 'été 1.wav'),
        song(2, 'cassé.mp3'),
        song(3, 'été 2.wav'),
      ];
      await service
          .playSong(queue.first, queue: queue, index: 0)
          .timeout(const Duration(seconds: 10));
      await until(
        () => service.currentSong == queue.last && failures.isNotEmpty,
        'le troisième morceau, le deuxième signalé',
      );
      expect(failures.single.song, queue[1]);
      expect(failures.single.canSkip, isFalse, reason: 'déjà passé au suivant');
    });

    test('répéter : la file, puis un seul morceau', () async {
      unawaited(player.play());
      await player.setLoopMode(LoopMode.all);
      await player.setAudioSource(
        ConcatenatingAudioSource(children: songs([0, 1])),
        initialIndex: 1,
      );
      await plays(1, 1);
      await plays(0, 0);
      await player.setLoopMode(LoopMode.one);
      await until(() => position() > 300, 'le morceau avancé');
      await until(() => position() < 60, 'le même morceau repris');
      expect(player.currentIndex, 0);
    });

    test('un choix remplacé aussitôt n’attend pas pour rien', () async {
      unawaited(player.play());
      final first = player.setAudioSource(
        ConcatenatingAudioSource(children: songs([0])),
      );
      final interrupted = expectLater(
        first.timeout(const Duration(seconds: 5)),
        anyOf(completes, throwsA(isA<PlayerInterruptedException>())),
      );
      await player.setAudioSource(
        ConcatenatingAudioSource(children: songs([4])),
      );
      await interrupted;
      await plays(0, 4);
    });
  });
}
