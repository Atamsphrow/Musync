// La recherche automatique des paroles : elle concerne le morceau qu'on
// écoute, et part donc quand il joue — même s'il était déjà là, en pause,
// comme à l'ouverture de Musync.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/lyrics/data/ai_lyrics_finder.dart';
import 'package:musync/features/lyrics/data/lyrics_provenance.dart';
import 'package:musync/features/lyrics/providers/background_lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

import 'desktop_shell_harness.dart';

class _NoLyrics extends LyricsStatusScanner {
  @override
  Future<LyricsStatus> statusOf(String filePath) async => LyricsStatus.none;
}

/// Finds nothing, and says what it was asked for.
class _Finder implements AiLyricsFinder {
  final asked = <String>[];

  @override
  Future<LyricsFindResult> findFor(
    Song song, {
    bool aiFallback = true,
    bool dryRun = false,
    bool explicit = false,
    bool reformulate = false,
    LyricsProvenanceOrigin origin = LyricsProvenanceOrigin.autoAi,
  }) async {
    asked.add(song.title);
    return const LyricsFindResult(verdict: LyricsFindVerdict.notFound);
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePlayer player;
  late _Finder finder;
  late bool isOnline;

  /// Musync, with its first song there but paused.
  Future<void> open() async {
    player = FakePlayer()..playing = false;
    player.song = player.songs.first;
    finder = _Finder();
    isOnline = true;
    final service = Provider(
      (ref) => BackgroundLyricsService(ref, isOnline: () async => isOnline),
    );
    final container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(player),
        lyricsStatusScannerProvider.overrideWithValue(_NoLyrics()),
        aiLyricsFinderProvider.overrideWithValue(finder),
      ],
    );
    addTearDown(container.dispose);
    container.read(service).start();
    await pumpEventQueue();
  }

  Future<void> change(Song song, {required bool playing}) async {
    player.change(song, playing: playing);
    await pumpEventQueue();
  }

  setUp(open);

  test('le morceau d’hier, en pause : cherché quand il est lancé', () async {
    expect(finder.asked, isEmpty);

    final song = player.songs.first;
    await change(song, playing: true);
    expect(finder.asked, [song.title]);

    await change(song, playing: false);
    await change(song, playing: true);
    expect(finder.asked, [song.title]);
  });

  test('un morceau lent à démarrer', () async {
    final song = player.songs[1];
    await change(song, playing: false);
    expect(finder.asked, isEmpty);
    await change(song, playing: true);
    expect(finder.asked, [song.title]);
  });

  test('hors ligne au départ : cherché à la reprise', () async {
    isOnline = false;
    final song = player.songs[1];
    await change(song, playing: true);
    expect(finder.asked, isEmpty);

    isOnline = true;
    await change(song, playing: false);
    await change(song, playing: true);
    expect(finder.asked, [song.title]);
  });

  test('chaque morceau qu’on écoute, une seule fois', () async {
    final [first, second, ...] = player.songs;
    await change(first, playing: true);
    await change(second, playing: true);
    await change(first, playing: true);
    expect(finder.asked, [first.title, second.title]);
  });
}
