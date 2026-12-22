// Écran « Pochettes manquantes » : seuls les morceaux sans pochette sont
// cherchés, rien n'est écrit avant « Intégrer », « Annuler » retire.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/cover_art_search.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/tag_edit_undo.dart';
import 'package:musync/features/library/ui/cover_art_screen.dart';

import 'fake_tag_edit_journal.dart';

Song _song(int id, String title, String artist) => Song(
  id: id,
  title: title,
  artist: artist,
  album: 'B',
  duration: 1000,
  filePath: '/m/$id.mp3',
);

class _Songs extends SongListNotifier {
  _Songs(this.songs);
  final List<Song> songs;
  @override
  Future<List<Song>> build() async => songs;
}

// 1×1 PNG.
final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  test('requête : le titre nettoyé, jamais un artiste inconnu', () {
    expect(
      coverQueryFor(
        _song(1, 'Ed Sheeran - Perfect (Official Video)',
            MusicScanner.unknownArtist),
      ),
      (title: 'Perfect', artist: 'Ed Sheeran'),
    );
    expect(coverQueryFor(_song(2, 'Perfect', MusicScanner.unknownArtist)),
        isNull);
  });

  testWidgets('cherche les sans-pochette, intègre les cochés, annule',
      (tester) async {
    final songs = [
      _song(1, 'Avec', 'A'),
      _song(2, 'Sans', 'A'),
      _song(3, 'Introuvable', 'A'),
    ];
    final searched = <int>[];
    final writes = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songListProvider.overrideWith(() => _Songs(songs)),
          tagEditJournalProvider.overrideWithValue(FakeTagEditJournal()),
        ],
        child: MaterialApp(
          home: CoverArtScreen(
            onWifi: () async => true,
            checker: (song) async => song.id == 1,
            finder: (song) async {
              searched.add(song.id);
              if (song.id != 2) return null;
              return FoundCover(
                candidate: CoverCandidate(
                  source: 'Deezer',
                  title: 'Sans',
                  artist: 'A',
                  imageUrl: Uri.parse('https://x/y.jpg'),
                ),
                bytes: _png,
                score: 0.9,
              );
            },
            reader: (song) async => _png,
            writer: (song, artwork) async {
              writes.add('${song.id}:${artwork.length}');
              return null;
            },
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(searched..sort(), [2, 3]);
    expect(find.text('Sans — A'), findsOneWidget);
    expect(find.textContaining('1 introuvable'), findsOneWidget);
    expect(writes, isEmpty);

    await tester.tap(find.text('Intégrer (1)'));
    await tester.pumpAndSettle();
    expect(writes, ['2:${_png.length}']);
    expect(find.text('1 pochette intégrée'), findsOneWidget);

    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(writes.last, '2:0');
  });

  testWidgets('données mobiles : rien ne part sans un appui, par lots de 50',
      (tester) async {
    final songs = [for (var i = 1; i <= 60; i++) _song(i, 'T$i', 'A')];
    final searched = <int>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songListProvider.overrideWith(() => _Songs(songs)),
          tagEditJournalProvider.overrideWithValue(FakeTagEditJournal()),
        ],
        child: MaterialApp(
          home: CoverArtScreen(
            onWifi: () async => false,
            checker: (song) async => false,
            finder: (song) async {
              searched.add(song.id);
              return null;
            },
            writer: (song, artwork) async => null,
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(searched, isEmpty);
    expect(find.text('Chercher en ligne (50 morceaux)'), findsOneWidget);
    expect(find.textContaining('données mobiles'), findsOneWidget);

    await tester.tap(find.text('Chercher en ligne (50 morceaux)'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(searched, hasLength(50));
    await tester.tap(find.text('Chercher les 10 suivants'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(searched, hasLength(60));
    expect(find.textContaining('suivants'), findsNothing);
  });
}
