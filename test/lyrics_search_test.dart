// Chercher un morceau par ses paroles : l'index (relecture par date,
// nettoyage LRC, pliage) et la recherche de la bibliothèque.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/lyrics_text_index.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';

LyricsPair _plain(String text) =>
    (synced: null, unsynced: UnsyncedLyrics(text));

Song _song(int id, String title, {String artist = 'A'}) => Song(
  id: id,
  title: title,
  artist: artist,
  album: 'B',
  duration: 200000,
  filePath: '/m/$id.mp3',
);

class _FixedSongList extends SongListNotifier {
  final List<Song> songs;
  _FixedSongList(this.songs);
  @override
  Future<List<Song>> build() async => songs;
}

void main() {
  group('texte des paroles', () {
    test('pliage : accents, casse, apostrophes et ponctuation', () {
      expect(foldLyricsForSearch('J’ai DÉJÀ dit, non !'), 'j ai deja dit non');
      expect(foldLyricsForSearch("j'ai  deja   dit"), 'j ai deja dit');
    });

    test('balises LRC retirées du texte simple', () {
      final lines = lyricsSearchLines(
        _plain('[ar:Moi]\n[00:01.20]Premier vers\n<00:02.00>Second '
            '<00:02.50>vers\n\n'),
      );
      expect(lines, ['Premier vers', 'Second vers']);
    });

    test('version synchronisée préférée au texte simple', () {
      final lines = lyricsSearchLines((
        synced: SyncedLyrics([
          const LyricLine(timestamp: Duration.zero, text: 'Calé'),
        ]),
        unsynced: const UnsyncedLyrics('Simple'),
      ));
      expect(lines, ['Calé']);
    });

    test('extrait : la ligne trouvée, ou les deux lignes enjambées', () {
      const lines = ['Il pleut sur la ville', 'Comme il pleut dans mon cœur'];
      expect(lyricsSnippet(lines, 'sur la ville'), 'Il pleut sur la ville');
      expect(
        lyricsSnippet(lines, foldLyricsForSearch('la ville, comme')),
        'Il pleut sur la ville / Comme il pleut dans mon cœur',
      );
      expect(lyricsSnippet(lines, 'soleil'), isNull);
    });
  });

  group('index', () {
    late Directory dir;
    late Map<String, int> mtimes;
    late Map<String, String> texts;
    late List<String> reads;

    LyricsTextIndex index() => LyricsTextIndex(
      cacheFile: () async => File('${dir.path}/index.json'),
      mtimeOf: (p) async => mtimes[p],
      readLyrics: (p) async {
        reads.add(p);
        return _plain(texts[p]!);
      },
    );

    setUp(() {
      dir = Directory.systemTemp.createTempSync('musync_lyrics_index');
      mtimes = {'/a': 1, '/b': 1};
      texts = {'/a': 'Bonjour soleil', '/b': 'Bonsoir la lune'};
      reads = [];
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('relit seulement les fichiers modifiés, oublie les absents', () async {
      final idx = index();
      var map = await idx.refresh(['/a', '/b']);
      expect(map['/a']!.folded, 'bonjour soleil');
      expect(reads, unorderedEquals(['/a', '/b']));

      reads.clear();
      mtimes['/b'] = 2;
      texts['/b'] = 'Bonne nuit';
      map = await idx.refresh(['/a', '/b']);
      expect(reads, ['/b']);
      expect(map['/b']!.folded, 'bonne nuit');

      map = await idx.refresh(['/a']);
      expect(map.keys, ['/a']);
    });

    test('rechargé depuis le disque sans relire les fichiers', () async {
      await index().refresh(['/a', '/b']);
      reads.clear();
      final map = await index().refresh(['/a', '/b']);
      expect(reads, isEmpty);
      expect(map['/b']!.lines, ['Bonsoir la lune']);
    });

    test('cache illisible : reconstruit', () async {
      File('${dir.path}/index.json').writeAsStringSync('{pas du json');
      final map = await index().refresh(['/a']);
      expect(map['/a']!.folded, 'bonjour soleil');
    });
  });

  group('recherche de la bibliothèque', () {
    ProviderContainer container(Map<String, LyricsTextEntry> index) {
      final songs = [
        _song(1, 'Soleil'),
        _song(2, 'Autre'),
        _song(3, 'Encore'),
      ];
      final c = ProviderContainer(
        overrides: [
          songListProvider.overrideWith(() => _FixedSongList(songs)),
          songsByStatusProvider.overrideWithValue(
            AsyncValue.data({LyricsStatus.plain: songs}),
          ),
          lyricsSearchIndexProvider.overrideWith((ref) async => index),
        ],
      );
      addTearDown(c.dispose);
      c.listen(filteredSongsForTabProvider(LyricsStatus.plain), (_, _) {});
      return c;
    }

    List<int> ids(ProviderContainer c) => [
      for (final s
          in c.read(filteredSongsForTabProvider(LyricsStatus.plain)).value ??
              <Song>[])
        s.id,
    ];

    test('titre d’abord, puis les morceaux trouvés par un vers', () async {
      final c = container({
        '/m/3.mp3': LyricsTextEntry.fromLines(1, ['Le soleil se lève']),
        '/m/1.mp3': LyricsTextEntry.fromLines(1, ['Rien à voir']),
      });
      await c.read(songListProvider.future);
      c.read(librarySearchProvider.notifier).state = 'soleil';
      await c.read(lyricsSearchIndexProvider.future);
      expect(ids(c), [1, 3]);
      expect(
        c.read(lyricsSearchMatchesProvider).snippets,
        {'/m/3.mp3': 'Le soleil se lève'},
      );
    });

    test('requête trop courte : les paroles ne sont pas consultées',
        () async {
      final c = container({
        '/m/2.mp3': LyricsTextEntry.fromLines(1, ['sol']),
      });
      await c.read(songListProvider.future);
      c.read(librarySearchProvider.notifier).state = 'sol';
      expect(ids(c), [1]);
      expect(c.read(lyricsSearchMatchesProvider).snippets, isEmpty);
    });
  });

  testWidgets('la ligne montre le vers trouvé à la place de l’album',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                SongTile(
                  song: _song(1, 'T', artist: 'X'),
                  onTap: () {},
                  lyricsMatch: 'Le soleil se lève',
                ),
                SongTile(song: _song(2, 'U', artist: 'X'), onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('X • « Le soleil se lève »'), findsOneWidget);
    expect(find.text('X • B'), findsOneWidget);
  });
}
