// La page « Veille paroles » : fond noir, contrôles au toucher, « Quitter »
// la ferme.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_screen.dart';

void main() {
  testWidgets('toucher montre les commandes ; Quitter ferme', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => openLockLyrics(context),
                child: const Text('ouvrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    expect(LockLyricsScreen.isOpen, isTrue);
    expect(find.text('♪'), findsOneWidget);

    await tester.tapAt(const Offset(400, 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Quitter'), findsOneWidget);

    await tester.tap(find.text('Quitter'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    debugPrint('TEXTS ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}');
    expect(find.text('ouvrir'), findsOneWidget);
    expect(LockLyricsScreen.isOpen, isFalse);
  });
}
