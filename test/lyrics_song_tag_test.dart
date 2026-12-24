// The floating bubble froze on the previous track's last line when the next
// track started: while the new lyrics load, the lyrics provider still holds
// the old track's value. Every value is now tagged with the song it was read
// for, and the bubble only samples lyrics whose tag matches the current song.
// These tests pin that contract.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/id3_writer.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Song songA;
  late Song songB;

  SyncedLyrics tagged(String word) => SyncedLyrics([
    LyricLine(timestamp: Duration.zero, text: '$word one'),
    LyricLine(timestamp: const Duration(seconds: 5), text: '$word two'),
  ]);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('musync_songtag_');
    for (final name in ['a.mp3', 'b.mp3']) {
      await File('${tempDir.path}/$name').writeAsBytes(List.filled(2048, 0));
    }
    await Id3Writer.writeLyrics('${tempDir.path}/a.mp3', synced: tagged('alpha'));
    await Id3Writer.writeLyrics('${tempDir.path}/b.mp3', synced: tagged('beta'));
    songA = Song(
      id: 1,
      title: 'A',
      artist: 'x',
      album: 'y',
      duration: 10000,
      filePath: '${tempDir.path}/a.mp3',
    );
    songB = Song(
      id: 2,
      title: 'B',
      artist: 'x',
      album: 'y',
      duration: 10000,
      filePath: '${tempDir.path}/b.mp3',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  testWidgets('the previous song is no longer polled', (tester) async {
    final looks = <String, int>{};
    await IOOverrides.runZoned(() async {
      final songState = StateProvider<Song?>((_) => songA);
      final container = ProviderContainer(
        overrides: [
          currentSongProvider.overrideWith(() => _WatchedSong(songState)),
        ],
      );
      container.listen(currentLyricsProvider, (_, _) {});
      await tester.pump(const Duration(seconds: 10));
      expect(looks[songA.filePath], greaterThan(3));

      container.read(songState.notifier).state = songB;
      await tester.pump(const Duration(seconds: 2));
      final last = looks[songA.filePath];
      await tester.pump(const Duration(seconds: 10));
      expect(looks[songB.filePath], greaterThan(3));
      expect(looks[songA.filePath], last);

      // Nor is the last one, once the app is closed: no timer is left.
      container.dispose();
      await tester.pump(const Duration(seconds: 2));
    }, createFile: (path) => _CountedFile(path, looks));
  });

  test('tags the lyrics with the song they were read for', () async {
    final container = ProviderContainer(
      overrides: [currentSongProvider.overrideWith(() => _FixedSong(songA))],
    );
    addTearDown(container.dispose);

    final pair = await container.read(currentLyricsProvider.future);
    expect(pair.song?.id, songA.id);
    expect(pair.synced?.lines.first.text, 'alpha one');
  });

  test('a song change never lets old lyrics claim to be the new song', () async {
    final songState = StateProvider<Song?>((_) => songA);
    final container = ProviderContainer(
      overrides: [currentSongProvider.overrideWith(() => _WatchedSong(songState))],
    );
    addTearDown(container.dispose);

    final pairA = await container.read(currentLyricsProvider.future);
    expect(pairA.song?.id, songA.id);

    // Switch to B. While B's lyrics load, the provider still exposes A's
    // tagged value (or nothing) — the tag is what tells the bubble not to
    // sample it with B's position.
    container.read(songState.notifier).state = songB;
    final exposed = container.read(currentLyricsProvider);
    final claimedSongId = exposed.valueOrNull?.song?.id;
    expect(
      claimedSongId == null || claimedSongId != songB.id,
      isTrue,
      reason: 'stale lyrics must never masquerade as the new song',
    );

    // Once loaded, the tag matches B and the words are B's.
    final pairB = await container.read(currentLyricsProvider.future);
    expect(pairB.song?.id, songB.id);
    expect(pairB.synced?.lines.first.text, 'beta one');
  });

  test('the line ticker follows the tag, not the stale value', () async {
    final songState = StateProvider<Song?>((_) => songA);
    final container = ProviderContainer(
      overrides: [currentSongProvider.overrideWith(() => _WatchedSong(songState))],
    );
    addTearDown(container.dispose);

    await container.read(currentLyricsProvider.future);
    container.read(songState.notifier).state = songB;
    // The ticker must not resolve an index from A's lines while B is current.
    final pair = container.read(currentLyricsProvider).valueOrNull;
    final usable = pair?.song?.id == songB.id ? pair?.synced : null;
    expect(usable, isNull);
  });
}

class _FixedSong extends CurrentSongNotifier {
  _FixedSong(this.song);
  final Song? song;

  @override
  Song? build() => song;
}

/// A file that is not there, counting how often it is looked at.
class _CountedFile extends Fake implements File {
  _CountedFile(this.path, this.looks);

  @override
  final String path;
  final Map<String, int> looks;

  @override
  Future<FileStat> stat() async {
    looks.update(path, (count) => count + 1, ifAbsent: () => 1);
    return FileStat.statSync('nowhere');
  }

  @override
  Future<bool> exists() async => false;
}

class _WatchedSong extends CurrentSongNotifier {
  _WatchedSong(this.source);
  final StateProvider<Song?> source;

  @override
  Song? build() => ref.watch(source);
}
