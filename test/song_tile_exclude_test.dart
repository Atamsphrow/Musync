// Menu ⋯ d'une ligne de la bibliothèque : « Exclure de la bibliothèque »,
// avec « Annuler » pour la remettre.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/excluded_files_store.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';
import 'package:musync/features/settings/providers/excluded_files_provider.dart';

class _MemoryStore extends ExcludedFilesStore {
  _MemoryStore(this.saved);
  List<String> saved;

  @override
  Future<List<String>> load() async => saved;

  @override
  Future<void> save(List<String> files) async => saved = files;
}

class _NoSongs extends SongListNotifier {
  @override
  Future<List<Song>> build() async => const [];
}

void main() {
  testWidgets('exclure ajoute le fichier sans perdre les autres ; annuler le '
      'remet', (tester) async {
    final store = _MemoryStore(['/m/deja.mp3']);
    const song = Song(
      id: 1,
      title: 'Titre',
      artist: 'A',
      album: 'B',
      duration: 1000,
      filePath: '/m/titre.mp3',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          excludedFilesStoreProvider.overrideWithValue(store),
          songListProvider.overrideWith(_NoSongs.new),
        ],
        child: MaterialApp(
          home: Scaffold(body: SongTile(song: song, onTap: () {})),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exclure de la bibliothèque'));
    await tester.pumpAndSettle();

    expect(store.saved, ['/m/deja.mp3', '/m/titre.mp3']);
    expect(find.text('« Titre » exclu de la bibliothèque'), findsOneWidget);

    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(store.saved, ['/m/deja.mp3']);
  });
}
