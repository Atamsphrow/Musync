// La version PC : choisir ses dossiers, et rien de ce qui n'existe que sur
// le téléphone.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/desktop/ui/keys_list.dart';
import 'package:musync/features/library/data/desktop/music_folders_store.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/music_folders_provider.dart';
import 'package:musync/features/library/ui/music_folders_section.dart';
import 'package:musync/features/settings/ui/playback_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoSongs extends SongListNotifier {
  @override
  Future<List<Song>> build() async => const [];
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => debugIsDesktopOverride = null);

  testWidgets('retirer un dossier de musique', (tester) async {
    SharedPreferences.setMockInitialValues({
      MusicFoldersStore.prefsKey: ['/a', '/b'],
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [songListProvider.overrideWith(_NoSongs.new)],
        child: const MaterialApp(home: Scaffold(body: MusicFoldersSection())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('/a'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pumpAndSettle();

    expect(find.text('/a'), findsNothing);
    expect(await const MusicFoldersStore().load(), ['/b']);
  });

  test('ajouter un dossier le garde', () async {
    SharedPreferences.setMockInitialValues({
      MusicFoldersStore.prefsKey: <String>[],
    });
    final container = ProviderContainer(
      overrides: [songListProvider.overrideWith(_NoSongs.new)],
    );
    addTearDown(container.dispose);
    await container.read(musicFoldersProvider.notifier).add('musique');
    expect(await container.read(musicFoldersProvider.future), ['musique']);
    expect(await const MusicFoldersStore().load(), ['musique']);
  });

  testWidgets('Lecture : seulement ce qui existe sur PC', (tester) async {
    Future<void> show() async {
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: const MaterialApp(home: Scaffold(body: PlaybackTab())),
        ),
      );
      await tester.pump();
    }

    await show();
    expect(find.text('Paroles partout'), findsOneWidget);

    debugIsDesktopOverride = true;
    await show();
    expect(find.text('Fondu entre morceaux'), findsOneWidget);
    expect(find.text('Paroles partout'), findsNothing);
  });

  testWidgets('Lecture : la liste des touches, sur PC seulement', (
    tester,
  ) async {
    for (final isOnDesktop in [false, true]) {
      debugIsDesktopOverride = isOnDesktop;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: const MaterialApp(home: Scaffold(body: PlaybackTab())),
        ),
      );
      await tester.pump();
      final keys = find.byType(KeysList, skipOffstage: false);
      expect(keys, isOnDesktop ? findsOneWidget : findsNothing);
      if (!isOnDesktop) continue;
      await tester.ensureVisible(keys);
      await tester.pump();
      expect(find.text('Espace'), findsOneWidget);
      expect(find.text('Retrouver le morceau dans la liste'), findsOneWidget);
    }
  });
}
