/// PC : quand les paroles s'écrivent, toutes seules ou à la demande, et où on
/// les retrouve ensuite.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/core/id3/id3_writer.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/song_path_moves.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/karaoke_fakes.dart';

const _text = '[Refrain]\nHello my world\n\n♪\n Goodbye ';

/// What the worker makes of [_text].
const _placed = WrittenLyrics(
  [
    SungLine('Hello my world', [
      SungWord('Hello', 1.5, 2),
      SungWord('my', 2, 2.25),
      SungWord('world', 2.25, 3),
    ]),
    SungLine('Goodbye', [SungWord('Goodbye', 4, 5)]),
  ],
  language: 'en',
  isKnown: true,
);

Matcher hasLines(int count) => isA<GeneratedLyrics>().having(
  (lyrics) => lyrics.lines,
  'lines',
  hasLength(count),
);

final _follow = Provider(
  (ref) =>
      (String from, String to) => followMovedSong(ref, from, to),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late List<Song> songs;
  late QueuePlayer player;
  late List<FakeWorker> workers;
  late ProviderContainer container;

  void start() {
    player = QueuePlayer(songs);
    workers = [];
    container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(player),
        karaokeFolderProvider.overrideWith((ref) async => folder),
        generatedLyricsStoreProvider.overrideWith(
          (ref) async =>
              GeneratedLyricsStore(Directory(p.join(folder.path, 'paroles'))),
        ),
        lyricsWordTimingsStoreProvider.overrideWithValue(
          LyricsWordTimingsStore(root: folder),
        ),
        karaokeProcessStarterProvider.overrideWithValue(() async {
          workers.add(FakeWorker());
          return workers.last;
        }),
      ],
    );
    container
      ..listen(karaokeProvider, (_, _) {})
      ..listen(currentLyricsProvider, (_, _) {});
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugIsDesktopOverride = true;
    folder = Directory.systemTemp.createTempSync('karaoke');
    songs = [
      for (var i = 0; i < 3; i++)
        Song(
          id: i + 1,
          title: 'Titre $i',
          artist: 'Artiste',
          album: 'Album',
          duration: 240000,
          filePath: p.join(folder.path, '$i.mp3'),
        ),
    ];
    for (final song in songs) {
      File(song.filePath).writeAsBytesSync(List.filled(4096, 7));
    }
    installModel(folder, KaraokeModel.voice);
    start();
  });
  tearDown(() {
    debugIsDesktopOverride = null;
    container.dispose();
    folder.deleteSync(recursive: true);
  });

  Future<void> settle() => settleKaraoke(container);
  KaraokeState state() => container.read(karaokeProvider);
  KaraokeNotifier karaoke() => container.read(karaokeProvider.notifier);
  Future<SyncedLyrics?> shown() async =>
      (await container.read(currentLyricsProvider.future)).synced;
  Future<void> writeText(Song song, String text) =>
      Id3Writer.writeLyrics(song.filePath, unsynced: UnsyncedLyrics(text));

  /// The voice is apart. If the lyrics are to be written as well, there is
  /// some of it left to listen to.
  Future<void> removeVoice() async {
    final worker = workers.last
      ..open()
      ..finishVoice()
      ..say(const SegmentDone(40, Duration(seconds: 2)));
    if (worker.lyrics == null) worker.say(const WorkFinished());
    await settle();
  }

  Future<void> writeLyrics([WrittenLyrics lyrics = _placed]) async {
    workers.last
      ..say(LyricsWritten(lyrics))
      ..say(const WorkFinished());
    await settle();
  }

  /// As when they are found online: in the file of the song being played.
  Future<void> findOnline() async {
    await Id3Writer.writeLyrics(
      player.currentSong!.filePath,
      synced: SyncedLyrics(const [
        LyricLine(timestamp: Duration(seconds: 1), text: 'Les vraies'),
      ]),
    );
    container.invalidate(currentLyricsProvider);
    expect((await shown())!.lines.single.text, 'Les vraies');
    await settle();
  }

  test('manquantes, elles s’écrivent dès que la voix arrive', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    await writeText(songs[0], _text);
    karaoke().toggle();
    await settle();
    final brief = workers.single.lyrics!;
    expect(brief.known, ['Hello my world', 'Goodbye']);
    expect(brief.language, isNull);
    expect(brief.isPrecise, isFalse);
    for (final path in [brief.encoder, brief.decoder, brief.vocabulary]) {
      expect(File(path).existsSync(), isTrue);
    }
    workers.single.open(count: 5);
    await settle();
    expect(state().isVoiceGone, isTrue);
    final share = (state().lyrics! as ListeningAlong).share;
    expect(share, inExclusiveRange(0, 0.5));
    workers.single.say(const LyricsProgress(0.5));
    await settle();
    expect((state().lyrics! as ListeningAlong).share, greaterThan(share));
    expect(await shown(), isNull);

    // They are there before the rest is over: the card may still be tried.
    workers.single
      ..finishVoice()
      ..say(const LyricsWritten(_placed));
    await settle();
    expect(workers.single.isRunning, isTrue);
    expect(state().lyrics, isNull);
    final lyrics = await shown();
    expect(lyrics, isA<GeneratedLyrics>());
    expect((lyrics! as GeneratedLyrics).source, LyricsSource.file);
    expect(lyrics.lines, [
      const LyricLine(
        timestamp: Duration(milliseconds: 1500),
        text: 'Hello my world',
        words: [
          LyricWord(
            start: Duration(milliseconds: 1500),
            duration: Duration(milliseconds: 500),
            text: 'Hello',
          ),
          LyricWord(
            start: Duration(seconds: 2),
            duration: Duration(milliseconds: 250),
            text: 'my',
          ),
          LyricWord(
            start: Duration(milliseconds: 2250),
            duration: Duration(milliseconds: 750),
            text: 'world',
          ),
        ],
      ),
      const LyricLine(
        timestamp: Duration(seconds: 4),
        text: 'Goodbye',
        words: [
          LyricWord(
            start: Duration(seconds: 4),
            duration: Duration(seconds: 1),
            text: 'Goodbye',
          ),
        ],
      ),
    ]);
    workers.single.say(const WorkFinished());
    await settle();
    // On to the next song, whose file has no text at all.
    expect(workers, hasLength(2));
    expect(workers.last.voiceJob.song, endsWith(songs[1].filePath));
    expect(workers.last.lyrics!.known, isNull);
  });

  test('elles se lisent à mesure qu’elles s’écrivent', () async {
    WrittenLyrics draft(int lines) => WrittenLyrics(
      [
        for (var i = 0; i < lines; i++)
          SungLine('Ligne $i', [SungWord('Ligne', 5.0 * i, 5.0 * i + 2)]),
      ],
      language: 'fr',
      isKnown: false,
    );
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().toggle();
    await settle();
    workers.last.say(LyricsDrafted(draft(2)));
    await settle();
    expect((await shown())!.lines.map((line) => line.text), [
      'Ligne 0',
      'Ligne 1',
    ]);
    expect(state().lyrics, isA<ListeningAlong>());
    workers.last.say(LyricsDrafted(draft(3)));
    await settle();
    expect(await shown(), hasLines(3));

    // What was read of them goes when they are not wanted after all.
    karaoke().cancelLyrics(player.currentSong!);
    await settle();
    expect(await shown(), isNull);
    workers.last.say(LyricsDrafted(draft(4)));
    await settle();
    expect(await shown(), isNull);

    // Those of the next song are there from its first note on.
    await removeVoice();
    expect(workers.last.voiceJob.song, endsWith(songs[1].filePath));
    workers.last.say(LyricsDrafted(draft(1)));
    await settle();
    expect(await shown(), isNull);
    player.change(songs[1], playing: true);
    await settle();
    expect(await shown(), hasLines(1));
    await removeVoice();
    await writeLyrics(draft(5));
    expect(await shown(), hasLines(5));
  });

  test('une langue choisie en route remplace ce qui s’écrivait', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    workers.single.open(count: 5);
    karaoke().writeLyrics(player.currentSong!, language: 'mg');
    await settle();
    expect(workers.single.lyrics!.language, 'mg');
    // Said before it knew.
    workers.single
      ..say(const LyricsDrafted(_placed))
      ..say(const LyricsWritten(_placed));
    await settle();
    expect(await shown(), isNull);
    expect(state().lyrics, isA<ListeningAlong>());
    workers.single.say(
      LyricsWritten(
        WrittenLyrics(_placed.lines, language: 'mg', isKnown: false),
      ),
    );
    await settle();
    expect(((await shown())! as GeneratedLyrics).language, 'mg');
  });

  test('impossibles pendant que la voix part, elles se font après', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().toggle();
    await settle();
    workers.last
      ..open(count: 5)
      ..say(const LyricsMissed(.memory, 'bad allocation'));
    await settle();
    expect(state().lyrics, isA<SeparatingVoice>());
    expect(state().isVoiceGone, isTrue);
    workers.last.finish();
    await settle();
    expect(workers, hasLength(2));
    expect(workers.last.lyricsJob.voice, workers.first.files.voice.path);
    await writeLyrics();
    // It is not tried again with the next song.
    expect(workers.last.voiceJob.song, endsWith(songs[1].filePath));
    expect(workers.last.lyrics, isNull);
  });

  test('si le calcul s’arrête net, la voix part seule d’abord', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().toggle();
    await settle();
    workers.last
      ..open(count: 5)
      ..kill();
    await settle();
    expect(workers, hasLength(2));
    expect(workers.last.voiceJob.song, endsWith(songs[0].filePath));
    expect(workers.last.lyrics, isNull);
    expect(state().failure, isNull);
    workers.last.kill();
    await settle();
    expect(state().failure, isNotNull);
  });

  test('pas sans modèle, ni quand le fichier en a déjà', () async {
    karaoke().toggle();
    await settle();
    await removeVoice();
    expect(state().lyrics, isNull);
    expect(workers.last.voiceJob.song, endsWith(songs[1].filePath));

    installModel(folder, KaraokeModel.lightLyrics);
    await Id3Writer.writeLyrics(
      songs[1].filePath,
      synced: SyncedLyrics(const [
        LyricLine(timestamp: Duration(seconds: 1), text: 'Déjà là'),
      ]),
    );
    player.change(songs[1], playing: true);
    await settle();
    await removeVoice();
    expect(state().lyrics, isNull);
    expect(workers.last.voiceJob.song, endsWith(songs[2].filePath));
  });

  test('trouvées en ligne entre-temps, elles ne sont plus à écrire', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().toggle();
    await settle();
    expect(state().lyrics, isA<ListeningAlong>());
    expect(workers.single.lyrics, isNotNull);
    await findOnline();
    expect(state().lyrics, isNull);
    expect(workers.single.lyrics, isNull);
    expect(workers.single.isRunning, isTrue, reason: 'la voix part toujours');
    await removeVoice();
    expect(workers.last.voiceJob.song, endsWith(songs[1].filePath));

    player.change(songs[1], playing: true);
    await settle();
    await removeVoice();
    expect(state().lyrics, isA<ListeningAlong>());
    final listening = workers.last;
    await findOnline();
    expect(state().lyrics, isNull);
    expect(listening.isRunning, isFalse);
    expect(workers.last.voiceJob.song, endsWith(songs[2].filePath));
  });

  test('trouvées en ligne, ni la demande ni la panne ne restent', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    await findOnline();
    expect(state().lyrics, isNull);
    expect(workers.single.isRunning, isFalse);

    player.change(songs[1], playing: true);
    await settle();
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    await removeVoice();
    workers.last.say(const LyricsMissed(.language, 'mg: 0.17'));
    await settle();
    expect(state().lyrics, isA<LyricsFailed>());
    await findOnline();
    expect(state().lyrics, isNull);
  });

  test('à refaire, la demande tient si on change de morceau', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    await removeVoice();
    await writeLyrics();
    karaoke().writeLyrics(player.currentSong!, language: 'fr');
    await settle();
    player.change(songs[1], playing: true);
    await settle();
    expect(await shown(), isNull);
    player.change(songs[0], playing: true);
    await settle();
    expect(await shown(), isA<GeneratedLyrics>());
    expect(state().lyrics, isA<ListeningToVoice>());
    expect(workers.last.lyrics!.language, 'fr');
    expect(workers.last.isRunning, isTrue);
  });

  test('les vraies retirées du fichier, elles sont à écrire', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    player.change(songs[2], playing: true);
    await findOnline();
    karaoke().toggle();
    await settle();
    await removeVoice();
    expect(workers, hasLength(1));
    await Id3Writer.writeLyrics(songs[2].filePath);
    container.invalidate(currentLyricsProvider);
    expect(await shown(), isNull);
    await settle();
    expect(workers.last.lyricsJob.lyrics.known, isNull);
    expect(state().lyrics, isA<ListeningToVoice>());
  });

  test('demandées, la voix reste, et le morceau suivant attend', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    expect(state().lyrics, isA<ListeningAlong>());
    await settle();
    expect(workers.single.voiceJob.song, endsWith(songs[0].filePath));
    // The song may well change meanwhile.
    player.change(songs[1], playing: true);
    await settle();
    expect(state().lyrics, isNull);
    expect(workers.single.isRunning, isTrue);
    await removeVoice();
    await writeLyrics();
    expect(workers, hasLength(1));
    expect(await shown(), isNull);
    player.change(songs[0], playing: true);
    await settle();
    expect(await shown(), isA<GeneratedLyrics>());
    expect(state().isOn, isFalse);
    expect(state().isVoiceGone, isFalse);
    expect(JustAudioMediaKit.soundOf!(songs[0].filePath), isNull);
  });

  test('le morceau en cours passe avant celles d’un autre', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    player.change(songs[2], playing: true);
    await settle();
    expect(workers.single.isRunning, isTrue);
    karaoke().toggle();
    await settle();
    expect(workers.first.isRunning, isFalse);
    expect(workers.last.voiceJob.song, endsWith(songs[2].filePath));
    await removeVoice();
    await writeLyrics();
    // Then the ones asked for before.
    expect(workers.last.voiceJob.song, endsWith(songs[0].filePath));
  });

  test('avec le meilleur modèle, dans la langue demandée', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    installModel(folder, KaraokeModel.preciseLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    expect(workers.single.lyrics!.isPrecise, isTrue);
    expect(workers.single.lyrics!.encoder, contains('paroles-precis'));
    await removeVoice();
    // Nothing is left to do but the lyrics.
    karaoke().writeLyrics(player.currentSong!, language: 'es');
    await settle();
    expect(workers, hasLength(2));
    expect(workers.first.isRunning, isFalse);
    expect(workers.last.lyricsJob.lyrics.language, 'es');
    expect(workers.last.lyricsJob.lyrics.isPrecise, isTrue);
    expect(state().lyrics, isA<ListeningToVoice>());
    // Asked for once more in the same one, it is already on it.
    karaoke().writeLyrics(player.currentSong!, language: 'es');
    await settle();
    expect(workers, hasLength(2));
    // It begins with what is about to be sung.
    final told = WorkerOrder.decode(workers.last.orders.last);
    expect(told, isA<ListeningPosition>());
  });

  test('écrites une fois, jusqu’à ce que le texte change', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    await writeText(songs[2], _text);
    player.change(songs[2], playing: true);
    karaoke().toggle();
    await settle();
    await removeVoice();
    await writeLyrics();
    expect(workers, hasLength(1));
    container.dispose();
    start();
    player.change(songs[2], playing: true);
    karaoke().toggle();
    await settle();
    expect(workers, isEmpty);
    expect(await shown(), isA<GeneratedLyrics>());

    // Another text: those made from the former one are no longer its own.
    await writeText(songs[2], 'Something else');
    container.invalidate(currentLyricsProvider);
    expect(await shown(), isNull);
    karaoke()
      ..toggle()
      ..toggle();
    await settle();
    expect(workers.single.lyricsJob.lyrics.known, ['Something else']);
  });

  test('supprimées, elles ne reviennent que si on les demande', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    player.change(songs[2], playing: true);
    karaoke().toggle();
    await settle();
    await removeVoice();
    await writeLyrics();
    expect(await shown(), isA<GeneratedLyrics>());
    await karaoke().removeLyrics(player.currentSong!);
    expect(await shown(), isNull);
    container.dispose();
    start();
    player.change(songs[2], playing: true);
    karaoke().toggle();
    await settle();
    expect(workers, isEmpty);
    expect(state().lyrics, isNull);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    expect(workers.single.lyricsJob.lyrics.known, isNull);
  });

  test('annulées, la voix part quand même', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().toggle();
    await settle();
    expect(state().lyrics, isA<ListeningAlong>());
    karaoke().cancelLyrics(player.currentSong!);
    await settle();
    expect(state().lyrics, isNull);
    expect(workers.single.lyrics, isNull);
    expect(workers.single.isRunning, isTrue);
    await removeVoice();
    expect(workers.last.voiceJob.song, endsWith(songs[1].filePath));
    // Without « Karaoké », nothing is left to do.
    karaoke().toggle();
    await settle();
    expect(workers.last.isRunning, isFalse);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    expect(workers.last.lyricsJob.lyrics.known, isNull);
    karaoke().cancelLyrics(player.currentSong!);
    await settle();
    expect(workers.last.isRunning, isFalse);
    expect(state().lyrics, isNull);
  });

  test('commencées, elles se finissent même si la voix revient', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().toggle();
    await settle();
    workers.last.open(count: 5);
    await settle();
    karaoke().toggle();
    await settle();
    expect(state().lyrics, isA<ListeningAlong>());
    await removeVoice();
    expect(workers.single.lyrics, isNotNull);
    expect(workers.single.isRunning, isTrue);
    expect(state().lyrics, isA<ListeningAlong>());
    karaoke().cancelLyrics(player.currentSong!);
    await settle();
    expect(workers.last.isRunning, isFalse);
    expect(state().lyrics, isNull);
  });

  test('une panne est dite, sans être retentée', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    await removeVoice();
    workers.last
      ..say(const LyricsMissed(.language, 'mg: 0.17'))
      ..say(const WorkFinished());
    await settle();
    final failed = state().lyrics! as LyricsFailed;
    expect(failed.cause, WorkFailure.language);
    expect(failed.reason, contains('langue'));
    expect(workers, hasLength(1));
    karaoke().writeLyrics(player.currentSong!, language: 'fr');
    await settle();
    expect(workers, hasLength(2));
    workers.last.say(const WorkFailed(.silence, 'NoLyricsHeard'));
    await settle();
    expect((state().lyrics! as LyricsFailed).cause, WorkFailure.silence);
    karaoke().cancelLyrics(player.currentSong!);
    await settle();
    expect(state().lyrics, isNull);

    // The voice could not be set apart: there will be no lyrics either.
    player.change(songs[1], playing: true);
    await settle();
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    workers.last.say(const WorkFailed(.song, 'cannot be read'));
    await settle();
    expect((state().lyrics! as LyricsFailed).reason, contains('lu'));
  });

  test('suivent un fichier renommé, et ne se voient pas ailleurs', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    await removeVoice();
    await writeLyrics();
    final path = p.join(folder.path, 'autre nom.mp3');
    File(songs[0].filePath).renameSync(path);
    await container.read(_follow)(songs[0].filePath, path);
    final renamed = songs[0].copyWith(id: 9, filePath: path);
    player.change(renamed, playing: true);
    await settle();
    expect(await shown(), isA<GeneratedLyrics>());
    karaoke().toggle();
    await settle();
    expect(state().isVoiceGone, isTrue);

    // The phone knows nothing about them.
    debugIsDesktopOverride = false;
    container.invalidate(currentLyricsProvider);
    expect(await shown(), isNull);
  });
}
