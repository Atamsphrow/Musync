// La fenêtre PC : navigation, lecture sans quitter la liste, grande vue,
// raccourcis, clic droit.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/bubble/providers/bubble_provider.dart';
import 'package:musync/features/desktop/ui/action_menu.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/desktop/ui/desktop_shell.dart';
import 'package:musync/features/desktop/ui/desktop_song_row.dart';
import 'package:musync/features/desktop/ui/now_playing_view.dart';
import 'package:musync/features/desktop/ui/player_bar.dart';
import 'package:musync/features/desktop/ui/side_panel.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/player/ui/player_screen.dart';
import 'package:musync/features/player/ui/queue_screen.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:musync/features/settings/ui/settings_screen.dart';

import 'desktop_shell_harness.dart';

/// Every song has its lyrics, read from no file.
class _AllSynced extends LyricsStatusScanner {
  @override
  Future<LyricsStatus> statusOf(String filePath) async => LyricsStatus.synced;
}

void main() {
  setUp(() => debugIsDesktopOverride = true);
  tearDown(() => debugIsDesktopOverride = null);

  /// Lets the timers of the lyrics view run out.
  Future<void> finish(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 6));

  Future<void> openBarMenu(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(DesktopPlayerBar),
        matching: find.byTooltip('Plus d’actions'),
      ),
    );
    await settle(tester);
  }

  testWidgets('un clic joue le morceau sans quitter la bibliothèque', (
    tester,
  ) async {
    final player = await pumpDesktop(tester);
    expect(find.byType(SyncedLyricsView), findsOneWidget);

    await tester.tap(find.text('La bohème').first);
    await settle(tester);

    expect(player.calls, contains('playSong 2'));
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.byType(DesktopSongRow), findsWidgets);
    await finish(tester);
  });

  testWidgets('les paroles sont plus grandes que sur le téléphone, et encore '
      'plus dans la grande vue', (tester) async {
    await pumpDesktop(tester);
    double size() => tester
        .widget<SyncedLyricsView>(find.byType(SyncedLyricsView).last)
        .fontSize!;
    expect(size(), 24);

    await tester.tap(find.byTooltip('Agrandir les paroles'));
    await settle(tester);
    expect(find.byType(NowPlayingView), findsOneWidget);
    expect(size(), greaterThan(30));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(NowPlayingView), findsNothing);
    await finish(tester);
  });

  testWidgets('la ligne chantée est au milieu, la molette suspend le suivi', (
    tester,
  ) async {
    await pumpDesktop(tester);
    final view = find.byType(SyncedLyricsView);
    final list = find.descendant(of: view, matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(list.first).position;
    final followed = position.pixels;
    expect(followed, greaterThan(0));

    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    mouse.hover(tester.getCenter(view));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await tester.pump(const Duration(seconds: 1));
    expect(position.pixels, closeTo(followed + 120, 1));
    await finish(tester);
  });

  testWidgets('la file prend la place des paroles, puis se ferme', (
    tester,
  ) async {
    await pumpDesktop(tester);
    await tester.tap(find.byTooltip('File d’attente'));
    await settle(tester);
    expect(find.byType(QueueListBody), findsOneWidget);
    expect(find.byType(SyncedLyricsView), findsNothing);

    await tester.tap(find.byTooltip('File d’attente'));
    await settle(tester);
    expect(find.byType(DesktopSidePanel), findsNothing);
    await finish(tester);
  });

  testWidgets('petite fenêtre : sans débordement, les paroles en grande vue', (
    tester,
  ) async {
    await pumpDesktop(tester, size: const Size(760, 560));
    expect(find.byType(DesktopSidePanel), findsNothing);

    await tester.tap(find.byTooltip('Paroles (Ctrl+L)'));
    await settle(tester);
    expect(find.byType(NowPlayingView), findsOneWidget);

    await tester.tap(find.byTooltip('Paroles (Ctrl+L)'));
    await settle(tester);
    expect(find.byType(NowPlayingView), findsNothing);
    await finish(tester);
  });

  testWidgets('Paramètres s’ouvrent au centre ; le menu en fait sortir', (
    tester,
  ) async {
    await pumpDesktop(tester);
    await tester.tap(find.text('Paramètres'));
    await settle(tester);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(DesktopSidePanel), findsOneWidget);

    await tester.tap(find.text('Sans paroles'));
    await settle(tester);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(contentNavigatorKey.currentState!.canPop(), isFalse);
    expect(find.text('Tout est déjà couvert'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('raccourcis : espace, flèches, Ctrl et volume', (tester) async {
    final player = await pumpDesktop(tester);
    player.calls.clear();
    Future<void> ctrl(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await ctrl(LogicalKeyboardKey.arrowRight);
    await ctrl(LogicalKeyboardKey.arrowLeft);
    await ctrl(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.pump();
    expect(player.calls, [
      'pause',
      'seekBy 5',
      'seekBy -5',
      'next',
      'previous',
      'volume 0.86', // le curseur à 95 %, au cube
      'volume 0.00',
      'volume 0.86', // le curseur à 95 %, au cube
    ]);
    await finish(tester);
  });

  testWidgets('N, P : suivant et précédent, une fois par appui', (
    tester,
  ) async {
    final player = await pumpDesktop(tester);
    player.calls.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    expect(player.calls, ['next', 'previous']);
    await finish(tester);
  });

  testWidgets('Espace et les flèches marchent sur chaque page', (tester) async {
    final player = await pumpDesktop(tester);
    for (final route in [
      AppRoutes.settings,
      AppRoutes.lyricsSearch,
      AppRoutes.syncEditor,
      AppRoutes.tagEditor,
    ]) {
      unawaited(
        contentNavigatorKey.currentState!.pushNamed(
          route,
          arguments: SongRouteArgs(song: player.song!),
        ),
      );
      await settle(tester);
      // Un éditeur peut s'ouvrir dans un champ : on en sort d'abord.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      player.calls.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(player.calls, ['pause', 'seekBy 5'], reason: route);
      contentNavigatorKey.currentState!.pop();
      await settle(tester);
    }
    await finish(tester);
  });

  testWidgets('Espace marche aussi par-dessus un menu ou une fenêtre', (
    tester,
  ) async {
    final player = await pumpDesktop(tester);
    await openBarMenu(tester);
    player.calls.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.calls, ['pause']);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);

    // Un bouton choisi au clavier garde Espace pour lui.
    final chosen = <String>[];
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(DesktopSidePanel)),
        builder: (_) => AlertDialog(
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => chosen.add('oui'),
              child: const Text('Oui'),
            ),
          ],
        ),
      ),
    );
    await settle(tester);
    player.calls.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.calls, isEmpty);
    expect(chosen, ['oui']);
    await finish(tester);
  });

  testWidgets('R retrouve dans la liste le morceau en cours', (tester) async {
    final songs = demoSongs(200);
    await pumpDesktop(
      tester,
      player: FakePlayer(song: songs[150], songs: songs),
      overrides: [lyricsStatusScannerProvider.overrideWithValue(_AllSynced())],
    );
    final list = find.byType(DesktopSongRow);
    bool isInSight() => tester
        .widgetList<DesktopSongRow>(list)
        .any((row) => row.song.id == songs[150].id);
    expect(isInSight(), isFalse);

    unawaited(contentNavigatorKey.currentState!.pushNamed(AppRoutes.settings));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await settle(tester);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(isInSight(), isTrue);
    await finish(tester);
  });

  testWidgets('le menu « Plus d’actions » reste court', (tester) async {
    await pumpDesktop(tester);
    await openBarMenu(tester);
    expect(
      tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(PopupMenuItem<MenuAction>),
              matching: find.byType(Text),
            ),
          )
          .map((text) => text.data),
      [
        'Rechercher des paroles en ligne',
        'Ajuster la synchronisation',
        'Éditer le texte des paroles',
        'Modifier les tags',
        'Files d’attente enregistrées',
      ],
    );
    await finish(tester);
  });

  testWidgets('petite fenêtre : le menu garde le karaoké, sans son bouton', (
    tester,
  ) async {
    await pumpDesktop(tester, size: const Size(760, 560));
    expect(find.byTooltip('Karaoké (K)'), findsNothing);
    await openBarMenu(tester);
    expect(find.text('Karaoké (K)'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Ctrl+F cherche ; les touches vont alors au champ', (
    tester,
  ) async {
    final player = await pumpDesktop(tester);
    player.calls.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    expect(player.calls, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(field.focusNode!.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.calls, ['pause']);
    await finish(tester);
  });

  testWidgets('clic droit : le menu du morceau ; Ctrl+clic : la sélection', (
    tester,
  ) async {
    await pumpDesktop(tester);
    await tester.tap(
      find.text('La bohème').first,
      buttons: kSecondaryMouseButton,
    );
    await settle(tester);
    expect(find.text('Jouer ensuite'), findsOneWidget);
    expect(find.text('Modifier les tags'), findsOneWidget);
    await tester.tap(find.text('Sélectionner'));
    await settle(tester);
    expect(find.text('1 sélectionné'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(find.text('Lucid Dreams').first);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.text('2 sélectionnés'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text('Synchronisées'), findsWidgets);
    expect(find.text('2 sélectionnés'), findsNothing);
    await finish(tester);
  });

  testWidgets('« Chercher les paroles » dans l’en-tête, pas flottant', (
    tester,
  ) async {
    await pumpDesktop(tester, status: LyricsStatus.none);
    expect(find.text('Chercher les paroles'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    await finish(tester);
  });

  testWidgets('au démarrage, les dossiers ne sont lus qu’une fois', (
    tester,
  ) async {
    DemoSongs.reads = 0;
    await pumpDesktop(tester);
    expect(DemoSongs.reads, 1);
    await finish(tester);
  });

  testWidgets('une liste vide ne défile pas', (tester) async {
    await pumpDesktop(tester);
    await tester.tap(find.text('Sans paroles'));
    await settle(tester);
    final empty = tester.element(find.text('Tout est déjà couvert'));
    expect(Scrollable.of(empty).position.maxScrollExtent, 0);
    await finish(tester);
  });

  testWidgets('la bulle d’Android n’est jamais interrogée', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('x-slayer/overlay_channel'),
      (call) async {
        calls.add(call.method);
        return false;
      },
    );
    await pumpDesktop(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(DesktopShell)),
    );
    await container.read(lyricsBubbleProvider.notifier).reconcile();
    expect(calls, isEmpty);
    await finish(tester);
  });

  testWidgets('rien en lecture : le panneau le dit', (tester) async {
    await pumpDesktop(tester, player: FakePlayer());
    expect(find.textContaining('Lancez un morceau'), findsOneWidget);
    await finish(tester);
  });
}
