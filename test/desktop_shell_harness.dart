// La fenêtre PC avec de faux morceaux et un faux lecteur, pour les tests.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/theme/app_theme.dart';
import 'package:musync/core/theme/artwork_scheme_provider.dart';
import 'package:musync/features/desktop/ui/desktop_shell.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/music_folders_provider.dart';
import 'package:musync/features/library/ui/widgets/song_artwork.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _names = [
  ('Été indien', 'Joe Dassin', 'Les plus belles chansons'),
  ('La bohème', 'Charles Aznavour', 'La bohème'),
  ('Lucid Dreams', 'Juice WRLD', 'Goodbye & Good Riddance'),
  ('Rano velona', 'Erick Manana', 'Vakoka'),
  (
    'Un titre de téléchargement vraiment très long (Official Video) [HD]',
    'Artiste au nom interminable feat. Un Autre Artiste',
    'Album',
  ),
  ('Someone Like You', 'Adele', '21'),
];

List<Song> demoSongs([int count = 24]) => [
  for (var i = 0; i < count; i++)
    Song(
      id: i + 1,
      title: _names[i % _names.length].$1,
      artist: _names[i % _names.length].$2,
      album: _names[i % _names.length].$3,
      duration: 185000 + i * 7000,
      filePath: '/music/$i.mp3',
    ),
];

const demoLines = [
  'Tu sais, je n’ai jamais été aussi heureux que ce matin-là',
  'Nous marchions sur une plage un peu comme celle-ci',
  'C’était l’automne, un automne où il faisait beau',
  'Une saison qui n’existe que dans le Nord de l’Amérique',
  'Là-bas on l’appelle l’été indien',
  'Mais c’était tout simplement le nôtre',
  'Avec ta robe longue',
  'Tu ressemblais à une aquarelle',
  'De Marie Laurencin',
  'Et je me souviens',
];

class FakePlayer extends AudioPlayerService {
  FakePlayer({this.song, List<Song>? songs}) : songs = songs ?? demoSongs();

  Song? song;
  final List<Song> songs;
  final calls = <String>[];
  bool playing = true;

  /// The queue given with the last playSong.
  List<Song>? lastQueue;

  @override
  Song? get currentSong => song;
  @override
  List<Song> get queue => songs;
  @override
  int get currentIndex => song == null ? -1 : songs.indexOf(song!);
  @override
  bool get isPlaying => playing;
  @override
  Duration get position => const Duration(seconds: 83);
  @override
  Stream<Song?> get currentSongStream => _songs.stream;
  @override
  Stream<int?> get currentIndexStream => Stream.value(currentIndex);
  @override
  Stream<Duration> get positionStream => Stream.value(position);
  @override
  Stream<Duration?> get durationStream =>
      Stream.value(const Duration(seconds: 260));
  @override
  Stream<PlayerState> get playerStateStream async* {
    yield PlayerState(playing, ProcessingState.ready);
    yield* _states.stream;
  }

  final _songs = StreamController<Song?>.broadcast();
  final _states = StreamController<PlayerState>.broadcast();

  /// The song and the play state change together, as when a file is opened.
  void change(Song next, {required bool playing}) {
    song = next;
    this.playing = playing;
    _songs.add(next);
    _states.add(PlayerState(playing, ProcessingState.ready));
  }

  @override
  Stream<bool> get shuffleModeEnabledStream => Stream.value(false);
  @override
  Stream<LoopMode> get loopModeStream => Stream.value(LoopMode.all);
  @override
  Future<void> playSong(
    Song song, {
    List<Song>? queue,
    int? index,
    Duration? fadeIn,
  }) async {
    lastQueue = queue;
    calls.add('playSong ${song.id}');
  }
  @override
  Future<void> play({Duration? fadeIn}) async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> next() async => calls.add('next');
  @override
  Future<void> previous() async => calls.add('previous');
  @override
  Future<void> seekBy(Duration delta) async =>
      calls.add('seekBy ${delta.inSeconds}');
  @override
  Future<void> setUserVolume(double volume) async =>
      calls.add('volume ${volume.toStringAsFixed(2)}');
  @override
  Future<bool> restoreLastPlayed(List<Song> library) async => false;
}

class DemoSongs extends SongListNotifier {
  DemoSongs(this.songs);
  final List<Song> songs;

  /// How many times the folders were read.
  static int reads = 0;

  @override
  Future<List<Song>> build() async {
    reads++;
    return songs;
  }
}

class _QuietQueues extends NamedQueuesController {
  @override
  NamedQueuesState build() => const NamedQueuesState();
  @override
  Future<void> syncActiveFromPlayer() async {}
  @override
  Future<void> remember(String name, List<Song> songs, {int index = 0}) async {}
}

/// Shows the window at [size], the first song playing unless told otherwise.
Future<FakePlayer> pumpDesktop(
  WidgetTester tester, {
  Size size = const Size(1280, 720),
  FakePlayer? player,
  Brightness brightness = Brightness.dark,
  ColorScheme? artwork,
  Uint8List? cover,
  LyricsStatus status = LyricsStatus.synced,
  Map<String, Object> prefs = const {},
  List<Override> overrides = const [],
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(prefs);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('flutter.baseflow.com/permissions/methods'),
    (call) async => switch (call.method) {
      'checkPermissionStatus' => 1,
      'requestPermissions' => {
        for (final p in call.arguments as List) p as int: 1,
      },
      _ => null,
    },
  );
  ThumbnailCache.instance.clear();

  final songs = player?.songs ?? demoSongs();
  final service = player ?? FakePlayer(song: songs.first, songs: songs);
  final playing = service.song;
  final scheme = ColorScheme.fromSeed(
    seedColor: AppTheme.brandSeed,
    brightness: brightness,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        songListProvider.overrideWith(() => DemoSongs(songs)),
        libraryWatcherProvider.overrideWithValue(null),
        lyricsStatusProvider.overrideWith(
          (ref) async => {for (final s in songs) s.filePath: status},
        ),
        libraryTabProvider.overrideWith((ref) => status),
        audioPlayerServiceProvider.overrideWithValue(service),
        namedQueuesProvider.overrideWith(_QuietQueues.new),
        artworkSchemeProvider.overrideWith((ref, request) async => artwork),
        currentLyricsProvider.overrideWith(
          (ref) async => (
            song: playing,
            synced: SyncedLyrics([
              for (var i = 0; i < demoLines.length; i++)
                LyricLine(
                  text: demoLines[i],
                  timestamp: Duration(seconds: 60 + i * 5),
                ),
            ]),
            unsynced: null,
          ),
        ),
        currentLineIndexProvider.overrideWith((ref) => Stream.value(4)),
        currentWordIndexProvider.overrideWith((ref) => Stream.value(null)),
        ...overrides,
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.fromScheme(scheme),
        navigatorKey: appNavigatorKey,
        home: const DesktopShell(),
      ),
    ),
  );
  await settle(tester);
  return service;
}

/// pumpAndSettle, for a screen whose animations may never end.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
