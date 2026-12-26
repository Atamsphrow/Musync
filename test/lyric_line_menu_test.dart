// Menu de la ligne (éditeur de synchro) : écouter depuis la ligne et
// ouvrir la fenêtre filtrée à partir d'elle.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/sync_editor/ui/widgets/lyric_line_tile.dart';

Widget _tile(LyricLine line, void Function(LyricLineAction) onAction) =>
    MaterialApp(
      home: Scaffold(
        body: LyricLineTile(
          line: line,
          isPlaying: false,
          isCursor: false,
          showTimestamp: true,
          onStamp: () {},
          onSelect: () {},
          onAction: onAction,
          onEditTimestamp: () {},
        ),
      ),
    );

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_vert));
  await tester.pumpAndSettle();
}

IconButton _playButton(WidgetTester tester) => tester.widget<IconButton>(
  find.ancestor(
    of: find.byIcon(Icons.play_arrow),
    matching: find.byType(IconButton),
  ),
);

Finder _menuItem(LyricLineAction action) => find.byWidgetPredicate(
  (w) =>
      w is PopupMenuItem<LyricLineAction> && w.value == action,
);

void main() {
  testWidgets('le menu : ▶ à côté de Modifier le texte, et Décaler à partir d\'ici', (
    tester,
  ) async {
    await tester.pumpWidget(
      _tile(
        const LyricLine(
          timestamp: Duration(milliseconds: 1500),
          text: 'Une',
        ),
        (_) {},
      ),
    );
    await _openMenu(tester);
    expect(find.byTooltip('Écouter à partir d\'ici'), findsOneWidget);
    expect(find.text('Modifier le texte'), findsOneWidget);
    expect(find.text('Décaler à partir d\'ici'), findsOneWidget);
    // Plus de phrase explicative sous « Décaler à partir d'ici ».
    expect(find.text('Ne montre que cette ligne et les suivantes'), findsNothing);
    expect(_playButton(tester).onPressed, isNotNull);
  });

  testWidgets('écouter envoie playFromHere sans fermer le menu',
      (tester) async {
    LyricLineAction? tapped;
    await tester.pumpWidget(
      _tile(
        const LyricLine(
          timestamp: Duration(milliseconds: 1500),
          text: 'Une',
        ),
        (a) => tapped = a,
      ),
    );
    await _openMenu(tester);
    await tester.tap(find.byTooltip('Écouter à partir d\'ici'));
    await tester.pumpAndSettle();
    expect(tapped, LyricLineAction.playFromHere);
    // Le menu reste ouvert : on peut réécouter, puis ajuster la ligne.
    expect(find.text('Modifier le texte'), findsOneWidget);
  });

  testWidgets('décaler à partir d\'ici envoie syncFromHere', (tester) async {
    LyricLineAction? tapped;
    await tester.pumpWidget(
      _tile(
        const LyricLine(
          timestamp: Duration(milliseconds: 1500),
          text: 'Une',
        ),
        (a) => tapped = a,
      ),
    );
    await _openMenu(tester);
    await tester.tap(find.text('Décaler à partir d\'ici'));
    await tester.pumpAndSettle();
    expect(tapped, LyricLineAction.syncFromHere);
  });

  testWidgets('écouter est désactivé sans horodatage', (tester) async {
    await tester.pumpWidget(
      _tile(const LyricLine(timestamp: null, text: '[Refrain]'), (_) {}),
    );
    await _openMenu(tester);
    expect(_playButton(tester).onPressed, isNull);
    // La fenêtre filtrée, elle, ne dépend pas de l'horodatage.
    expect(
      tester.widget<PopupMenuItem<LyricLineAction>>(
        _menuItem(LyricLineAction.syncFromHere),
      ).enabled,
      isTrue,
    );
  });
}
