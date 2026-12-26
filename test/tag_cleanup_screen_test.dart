// Écran « Nettoyer titres et artistes » : rien d'écrit avant « Corriger »,
// seuls les morceaux cochés, et « Annuler » remet les tags d'avant.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/tag_edit_undo.dart';
import 'package:musync/features/library/ui/tag_cleanup_screen.dart';

import 'fake_tag_edit_journal.dart';

Song _song(int id, String title, String artist) => Song(
  id: id,
  title: title,
  artist: artist,
  album: 'B',
  duration: 1000,
  filePath: '/m/$title.mp3',
);

class _Songs extends SongListNotifier {
  _Songs(this.songs);
  final List<Song> songs;
  @override
  Future<List<Song>> build() async => songs;
}

void main() {
  testWidgets('propose, n’écrit que les cochés, annule', (tester) async {
    final songs = [
      _song(1, 'Ed Sheeran - Perfect (Official Music Video)',
          MusicScanner.unknownArtist),
      _song(2, 'Adele - Hello (Lyrics)', MusicScanner.unknownArtist),
      _song(3, 'Propre', 'Artiste'),
    ];
    final writes = <String>[];
    final journal = FakeTagEditJournal();
    final titles = {for (final s in songs) s.id: s.title};
    final artists = <int, String?>{};
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songListProvider.overrideWith(() => _Songs(songs)),
          tagEditJournalProvider.overrideWithValue(journal),
        ],
        child: MaterialApp(
          home: TagCleanupScreen(
            reader: (song) async => (
              title: titles[song.id],
              artist: artists[song.id],
            ),
            writer: (song, {title, artist}) async {
              writes.add('${song.id}:$title|$artist');
              if (title != null) titles[song.id] = title;
              if (artist != null) artists[song.id] = artist;
              return null;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Perfect — Ed Sheeran'), findsOneWidget);
    expect(find.text('Hello — Adele'), findsOneWidget);
    expect(find.textContaining('Propre'), findsNothing);
    expect(writes, isEmpty);

    // Décocher Adele, puis corriger.
    await tester.tap(find.text('Hello — Adele'));
    await tester.pump();
    await tester.tap(find.text('Corriger (1)'));
    await tester.pumpAndSettle();
    expect(writes, ['1:Perfect|Ed Sheeran']);
    expect(find.text('1 morceau corrigé'), findsOneWidget);

    // Annulable plus tard aussi, depuis l'historique.
    expect(journal.batches.values.single.single.filePath, songs[0].filePath);

    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    // Remis à l'identique : l'ancien titre, l'artiste absent (vidé).
    expect(writes.last,
        '1:Ed Sheeran - Perfect (Official Music Video)|');
    expect(journal.batches, isEmpty);
  });

  testWidgets('tags illisibles : compté en échec, rien écrit, écran libre',
      (tester) async {
    final writes = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songListProvider.overrideWith(
            () => _Songs([
              _song(1, 'Adele - Hello (Lyrics)', MusicScanner.unknownArtist),
            ]),
          ),
        ],
        child: MaterialApp(
          home: TagCleanupScreen(
            reader: (song) async => throw const FormatException('illisible'),
            writer: (song, {title, artist}) async {
              writes.add('${song.id}');
              return null;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Corriger (1)'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.text('0 morceau corrigé — 1 échec'), findsOneWidget);
    // Plus de barre de progression : l'écran n'est pas resté occupé.
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pump(const Duration(seconds: 5)); // le message se retire
  });

  testWidgets('sauvegarde impossible : rien n’est écrit', (tester) async {
    final writes = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songListProvider.overrideWith(
            () => _Songs([
              _song(1, 'Adele - Hello (Lyrics)', MusicScanner.unknownArtist),
            ]),
          ),
          tagEditJournalProvider.overrideWithValue(
            FakeTagEditJournal()..broken = true,
          ),
        ],
        child: MaterialApp(
          home: TagCleanupScreen(
            reader: (song) async => (title: song.title, artist: null),
            writer: (song, {title, artist}) async {
              writes.add('${song.id}');
              return null;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Corriger (1)'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.text('0 morceau corrigé — 1 échec'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}
