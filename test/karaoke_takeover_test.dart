/// PC : l'instrumental joué dès qu'un passage est prêt, pendant que la voix du
/// reste du morceau s'enlève encore.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

/// More than the 5.85 seconds of music a segment is worth.
const Duration _slow = Duration(seconds: 9);

Duration _at(double seconds) =>
    Duration(milliseconds: (seconds * 1000).round());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late QueuePlayer player;
  late List<FakeWorker> workers;
  late ProviderContainer container;

  /// Musync, as it is started.
  void start() {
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
    )..listen(karaokeProvider, (_, _) {});
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('bascule');
    installModel(folder, KaraokeModel.voice);
    start();
  });
  tearDown(() {
    container.dispose();
    folder.deleteSync(recursive: true);
  });

  Future<void> settle() => settleKaraoke(container);
  KaraokeState state() => container.read(karaokeProvider);
  KaraokeNotifier karaoke() => container.read(karaokeProvider.notifier);
  String? soundOf(Song song) => JustAudioMediaKit.soundOf!(song.filePath);
  bool isInstrumentalPlayed() =>
      soundOf(player.song!) == workers.first.files.instrumental.path;

  Future<void> toggle() async {
    karaoke().toggle();
    await settle();
  }

  Future<void> seek(double seconds) async {
    await player.seekTo(_at(seconds));
    await settle();
  }

  /// Has the last worker say that these [segments] are done.
  Future<void> done(Iterable<int> segments, {Duration took = _slow}) async {
    for (final index in segments) {
      workers.last.say(SegmentDone(index, took));
    }
    await settle();
  }

  test('il attend la voix qui ne part que plus loin, puis il reste', () async {
    await toggle();
    workers.last.open();
    // From 23.4 to 31.2 s, then to 37.05 s; the one before will be there in
    // time, for 17.55 s.
    await done([4]);
    expect(isInstrumentalPlayed(), isTrue);
    expect(state().isVoiceGone, isFalse);
    expect(state().isVoiceBack, isFalse);
    expect(state().wait!.inMilliseconds, closeTo(17550, 300));
    await done([5]);
    await seek(24);
    expect(state().isVoiceGone, isTrue);
    expect(state().wait, isNull);
    // It is slower than the music: the voice comes back, the file stays.
    await seek(38);
    expect(state().isVoiceGone, isFalse);
    expect(state().isVoiceBack, isTrue);
    expect(state().wait, greaterThan(const Duration(seconds: 9)));
    expect(isInstrumentalPlayed(), isTrue);
    await toggle();
    expect(soundOf(player.song!), isNull);
    expect(state().isVoiceBack, isFalse);
  });

  test('la voix part et revient à l’heure, sans rien attendre', () async {
    await toggle();
    workers.last.open();
    // Up to 7.8 s; then from 17.55 s on.
    await done([0, 3]);
    await player.seekTo(_at(6.2));
    expect(state().isVoiceGone, isTrue);
    player.at = _at(6.5);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(state().isVoiceGone, isFalse);
    await player.seekTo(_at(17.4));
    expect(state().isVoiceGone, isFalse);
    player.at = _at(17.7);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(state().isVoiceGone, isTrue);
  });

  test('en pause, rien ne bouge', () async {
    await toggle();
    workers.last.open();
    await done([0]);
    player
      ..playing = false
      ..at = _at(6.2);
    await player.seekTo(_at(6.2));
    player.at = _at(6.5);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(state().isVoiceGone, isTrue);
  });

  test('le suivant commence sans la voix, même à moitié fait', () async {
    await toggle();
    workers.last
      ..open()
      ..finish();
    await settle();
    final next = player.songs[1];
    workers.last.open();
    await settle();
    expect(soundOf(next), isNull);
    await done([0], took: const Duration(seconds: 2));
    final instrumental = workers.last.files.instrumental.path;
    expect(soundOf(next), instrumental);
    player
      ..at = Duration.zero
      ..change(next, playing: true);
    await settle();
    expect(state().isVoiceGone, isTrue);
    expect(soundOf(next), instrumental);
  });

  test('une panne rend le morceau avant d’effacer ce qui est joué', () async {
    await toggle();
    workers.last.open();
    await done([0, 1, 2]);
    expect(state().isVoiceGone, isTrue);
    final file = workers.last.files.instrumental;
    final wasThere = <bool>[];
    container.listen(karaokeProvider, (before, state) {
      if (!before!.isVoiceGone || state.isVoiceGone) return;
      expect(soundOf(player.song!), isNull);
      wasThere.add(file.existsSync());
    });
    workers.last.say(const WorkFailed(.memory, 'bad allocation'));
    await settle();
    expect(wasThere, [true]);
    expect(file.existsSync(), isFalse);
  });

  test('l’allure de l’ordinateur est retenue pour les suivants', () async {
    await toggle();
    expect(workers.last.voiceJob.pace, isNull);
    workers.last.open();
    await done([0, 1, 2]);
    workers.last.finish();
    await settle();
    expect(workers, hasLength(2));
    expect(workers.last.voiceJob.pace, _slow);
    workers.last.open();
    await done([4], took: const Duration(milliseconds: 9300));

    // And the next time Musync is started; for so little, it was not changed.
    container.dispose();
    start();
    player.change(player.songs[1], playing: true);
    await toggle();
    expect(workers.last.voiceJob.pace, _slow);
    workers.last.open();
    await settle();
    expect(state().wait, greaterThan(const Duration(seconds: 15)));
    await done([4], took: const Duration(seconds: 4));
    workers.last.finish();
    await settle();
    expect(workers.last.voiceJob.pace, const Duration(seconds: 4));
  });
}
