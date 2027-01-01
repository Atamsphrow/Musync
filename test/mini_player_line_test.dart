// Le mini-lecteur du téléphone : la ligne en cours laisse la place à la
// suivante sans changer de hauteur.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/mini_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';

void main() {
  testWidgets('d’une ligne à l’autre, sans bouger le reste', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final song = demoSongs(1).single;
    final index = StreamController<int?>();
    addTearDown(index.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(
            FakePlayer(song: song, songs: [song]),
          ),
          currentLyricsProvider.overrideWith(
            (ref) async => (
              song: song,
              synced: SyncedLyrics([
                for (final (i, text) in demoLines.indexed)
                  LyricLine(text: text, timestamp: Duration(seconds: i)),
              ]),
              unsynced: null,
            ),
          ),
          currentLineIndexProvider.overrideWith((ref) => index.stream),
        ],
        child: MaterialApp(
          home: Scaffold(
            bottomNavigationBar: DockedMiniPlayer(onLongPress: () async {}),
          ),
        ),
      ),
    );
    index.add(4);
    await settle(tester);
    expect(find.text(demoLines[4]), findsOneWidget);
    final size = tester.getSize(find.byType(MiniPlayer));

    index.add(5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(MiniPlayer)), size);
    await settle(tester);
    expect(find.text(demoLines[4]), findsNothing);
    expect(find.text(demoLines[5]), findsOneWidget);
  });
}
