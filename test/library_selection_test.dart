// Sélection multiple de la bibliothèque : appui long, tout sélectionner,
// et les actions groupées.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/excluded_files_store.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/library_selection_provider.dart';
import 'package:musync/features/library/ui/library_selection_actions.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';
import 'package:musync/features/settings/providers/excluded_files_provider.dart';

Song _song(int id) => Song(
  id: id,
  title: 'T$id',
  artist: 'A',
  album: 'B',
  duration: 1000,
  filePath: '/m/$id.mp3',
);

class _MemoryStore extends ExcludedFilesStore {
  _MemoryStore(this.saved);
  List<String> saved;
  int saves = 0;

  @override
  Future<List<String>> load() async => saved;

  @override
  Future<void> save(List<String> files) async {
    saves++;
    saved = files;
  }
}

class _NoSongs extends SongListNotifier {
  @override
  Future<List<Song>> build() async => const [];
}

void main() {
  test('basculer, tout sélectionner (aller-retour), vider', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final sel = c.read(librarySelectionProvider.notifier);
    sel.toggle(_song(2));
    sel.toggle(_song(1));
    expect(c.read(librarySelectionProvider).keys, ['/m/2.mp3', '/m/1.mp3']);
    sel.toggle(_song(2));
    expect(c.read(librarySelectionProvider).keys, ['/m/1.mp3']);

    sel.toggleAll([_song(1), _song(3)]);
    expect(c.read(librarySelectionProvider).keys, ['/m/1.mp3', '/m/3.mp3']);
    sel.toggleAll([_song(1), _song(3)]);
    expect(c.read(librarySelectionProvider), isEmpty);
  });

  testWidgets('en sélection : coche à la place de la pochette, pas de ⋯',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                SongTile(song: _song(1), onTap: () {}, selected: true),
                SongTile(song: _song(2), onTap: () {}, selected: false),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    expect(find.byTooltip('Options'), findsNothing);
  });

  testWidgets('exclure la sélection : un seul enregistrement, annulable',
      (tester) async {
    final store = _MemoryStore(['/m/deja.mp3']);
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          excludedFilesStoreProvider.overrideWithValue(store),
          songListProvider.overrideWith(_NoSongs.new),
        ],
        child: MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [
                Consumer(
                  builder: (context, r, _) {
                    ref = r;
                    return LibrarySelectionActions(
                      visibleSongs: [_song(1), _song(2)],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    ref.read(librarySelectionProvider.notifier).toggle(_song(1));
    ref.read(librarySelectionProvider.notifier).toggle(_song(2));
    await tester.pump();

    await tester.tap(find.byTooltip('Plus d’actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exclure'));
    await tester.pumpAndSettle();

    expect(store.saved, ['/m/1.mp3', '/m/2.mp3', '/m/deja.mp3']);
    expect(store.saves, 1);
    expect(ref.read(librarySelectionProvider), isEmpty);
    expect(find.text('2 morceaux exclus de la bibliothèque'), findsOneWidget);

    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(store.saved, ['/m/deja.mp3']);
  });

  testWidgets('tout sélectionner prend l’onglet affiché', (tester) async {
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [
                Consumer(
                  builder: (context, r, _) {
                    ref = r;
                    return LibrarySelectionActions(
                      visibleSongs: [_song(1), _song(2), _song(3)],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    ref.read(librarySelectionProvider.notifier).toggle(_song(1));
    await tester.pump();
    await tester.tap(find.byTooltip('Tout sélectionner'));
    await tester.pump();
    expect(ref.read(librarySelectionProvider), hasLength(3));
    expect(find.byTooltip('Tout désélectionner'), findsOneWidget);
  });
}
