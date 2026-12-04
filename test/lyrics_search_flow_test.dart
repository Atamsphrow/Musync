// Page « Rechercher des paroles » : deviner puis chercher à l'ouverture,
// deux essais automatiques au plus sans toucher aux champs, puis manuel ;
// l'ordre d'affichage des résultats.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/filename_guess.dart';
import 'package:musync/features/lyrics/data/lyrics_repository.dart';
import 'package:musync/features/lyrics/data/lyrics_source_health.dart';
import 'package:musync/features/lyrics/data/providers/lyrics_provider_interface.dart';
import 'package:musync/features/lyrics/providers/search_provider.dart';
import 'package:musync/features/lyrics/ui/lyrics_search_screen.dart';
import 'package:musync/features/lyrics/ui/source_picker_sheet.dart';

class _EmptySource extends LyricsSource {
  final queries = <({String title, String artist})>[];

  @override
  String get name => 'Vide';

  @override
  Future<List<LyricsSearchResult>> search({
    required String title,
    required String artist,
    String? album,
    int? durationMs,
    FilenameGuess? filenameGuess,
  }) async {
    queries.add((title: title, artist: artist));
    return const [];
  }
}

LyricsSearchResult _r(
  String title, {
  bool synced = false,
  bool words = false,
  double confidence = 0.9,
}) =>
    LyricsSearchResult(
      source: 'S',
      title: title,
      artist: 'A',
      syncedLyrics: synced
          ? SyncedLyrics([
              LyricLine(
                timestamp: Duration.zero,
                text: 'la',
                words: words
                    ? const [
                        LyricWord(
                          start: Duration.zero,
                          duration: Duration(milliseconds: 100),
                          text: 'la',
                        ),
                      ]
                    : const [],
              ),
            ])
          : null,
      unsyncedLyrics: synced ? null : const UnsyncedLyrics('la'),
      confidence: confidence,
    );

void main() {
  test('ordre : mot à mot, synchro ; le texte seul seulement sans synchro', () {
    final ordered = lyricsDisplayOrder([
      _r('texte', confidence: 0.99),
      _r('synchro', synced: true, confidence: 0.95),
      _r('mots', synced: true, words: true, confidence: 0.8),
      _r('douteux', synced: true, words: true, confidence: 0.2),
    ]);
    expect(ordered.map((r) => r.title), ['mots', 'synchro', 'douteux']);
    expect(
      lyricsDisplayOrder([_r('a'), _r('b', confidence: 0.95)])
          .map((r) => r.title),
      ['a', 'b'],
    );
  });

  testWidgets('deux essais automatiques sans vider les champs, puis manuel',
      (tester) async {
    final source = _EmptySource();
    final health = LyricsSourceHealth();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lyricsSourceHealthProvider.overrideWithValue(health),
          lyricsRepositoryProvider.overrideWithValue(
            LyricsRepository(sources: [source], health: health),
          ),
        ],
        child: const MaterialApp(
          home: LyricsSearchScreen(
            song: Song(
              id: 1,
              title: 'ALG - Biloo (Official Video)',
              artist: '<unknown>',
              album: '',
              duration: 200000,
              filePath: '/m/ALG - Biloo (Official Video).mp3',
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Deviné à l'ouverture, cherché, puis un seul autre essai.
    expect(source.queries.first, (title: 'Biloo', artist: 'ALG'));
    expect(source.queries, hasLength(kAutoSearchAttempts));
    // Les champs n'ont pas bougé pendant l'essai automatique.
    expect(find.widgetWithText(TextField, 'Biloo'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'ALG'), findsOneWidget);
    expect(find.textContaining('après 2 essais'), findsOneWidget);

    // Rechercher : exactement les champs, une fois, rien derrière.
    await tester.tap(find.text('Rechercher'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(source.queries, hasLength(kAutoSearchAttempts + 1));
    expect(source.queries.last, (title: 'Biloo', artist: 'ALG'));
    expect(find.textContaining('essais automatiques'), findsNothing);
  });

  testWidgets('autre source sans résultat : message dans la feuille, liste '
      'gardée', (tester) async {
    final source = _EmptySource();
    final health = LyricsSourceHealth();
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lyricsSourceHealthProvider.overrideWithValue(health),
          lyricsRepositoryProvider.overrideWithValue(
            LyricsRepository(sources: [source], health: health),
          ),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, r, _) {
              ref = r;
              return Scaffold(
                body: TextButton(
                  onPressed: () => showSourcePickerSheet(
                    context: context,
                    title: 'Biloo',
                    artist: 'ALG',
                  ),
                  child: const Text('ouvrir'),
                ),
              );
            },
          ),
        ),
      ),
    );
    final before = [_r('déjà là', synced: true)];
    ref.read(lyricsSearchResultsProvider.notifier).state = before;
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vide'));
    await tester.pumpAndSettle();

    expect(find.text('Vide n’a rien trouvé pour ce morceau.'), findsOneWidget);
    expect(ref.read(lyricsSearchResultsProvider), before);
  });
}
