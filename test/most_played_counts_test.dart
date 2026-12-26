// « Les plus écoutés » affiche le nombre d'écoutes de chaque morceau.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/ui/library_sections.dart';
import 'package:musync/features/library/ui/song_collection.dart';

void main() {
  test('badge : « 12× », lu « 12 écoutes » ; rien sans écoute', () {
    expect(listenCountBadge(12), (badge: '12×', label: '12 écoutes'));
    expect(listenCountBadge(1), (badge: '1×', label: '1 écoute'));
    expect(listenCountBadge(0), isNull);
    expect(listenCountBadge(null), isNull);
  });

  testWidgets('chaque ligne montre son nombre d\'écoutes', (tester) async {
    const songs = [
      Song(id: 1, title: 'A', artist: 'X', album: 'Y', duration: 1000,
          filePath: '/m/a.mp3'),
      Song(id: 2, title: 'B', artist: 'X', album: 'Y', duration: 1000,
          filePath: '/m/b.mp3'),
    ];
    const counts = {'/m/a.mp3': 42, '/m/b.mp3': 7};
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SongCollectionList(
              songs: songs,
              badgeFor: (song) => listenCountBadge(counts[song.filePath]),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('42×'), findsOneWidget);
    expect(find.text('7×'), findsOneWidget);
  });
}
