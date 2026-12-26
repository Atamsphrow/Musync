// Le filtre « Mot à mot » de l'onglet Synchronisées : seuls les morceaux
// dont les paroles sont calées mot par mot, et il suit le store des mots.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

Song _song(int id) => Song(
  id: id,
  title: 'T$id',
  artist: 'A',
  album: 'B',
  duration: 200000,
  filePath: '/m/$id.mp3',
);

final _words = SyncedLyrics([
  const LyricLine(
    timestamp: Duration(seconds: 1),
    text: 'mot',
    words: [
      LyricWord(
        start: Duration(seconds: 1),
        duration: Duration(milliseconds: 100),
        text: 'mot',
      ),
    ],
  ),
]);

void main() {
  test('filtre activé : seulement les mot à mot ; il suit les ajouts',
      () async {
    final dir = Directory.systemTemp.createTempSync('musync_filter');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = LyricsWordTimingsStore(root: dir);
    await store.saveWords('/m/2.mp3', _words);

    final container = ProviderContainer(
      overrides: [
        lyricsWordTimingsStoreProvider.overrideWithValue(store),
        songsByStatusProvider.overrideWithValue(
          AsyncValue.data({
            LyricsStatus.synced: [_song(1), _song(2), _song(3)],
            LyricsStatus.plain: [_song(4)],
          }),
        ),
      ],
    );
    addTearDown(container.dispose);
    List<int> ids(LyricsStatus tab) => [
      for (final s
          in container.read(filteredSongsForTabProvider(tab)).value ?? <Song>[])
        s.id,
    ];
    container.listen(filteredSongsForTabProvider(LyricsStatus.synced), (_, _) {});

    expect(ids(LyricsStatus.synced), [1, 2, 3]);
    container.read(syncedWordsOnlyProvider.notifier).state = true;
    await container.read(wordTimedPathsProvider.future);
    expect(ids(LyricsStatus.synced), [2]);
    // Les autres onglets ne sont pas filtrés.
    expect(ids(LyricsStatus.plain), [4]);

    // Des paroles mot à mot arrivent pour le morceau 3 : il apparaît.
    await store.saveWords('/m/3.mp3', _words);
    await container.read(wordTimedPathsProvider.future);
    expect(ids(LyricsStatus.synced), [2, 3]);
  });
}
