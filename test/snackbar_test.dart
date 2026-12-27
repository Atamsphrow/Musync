// Les messages en bas de l'écran, au téléphone comme sur PC.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/utils/snackbar.dart';

void main() {
  testWidgets('un message s’en va en moins de trois secondes, même avec un '
      'bouton', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) =>
            PassingMessenger(key: appMessengerKey, child: child!),
        home: const Scaffold(),
      ),
    );
    var isUndone = false;
    void show() => appMessengerKey.currentState!.showOnly(
      SnackBar(
        content: const Text('Paroles ajoutées.'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Annuler',
          onPressed: () => isUndone = true,
        ),
      ),
    );

    show();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 1700));
    expect(find.text('Paroles ajoutées.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Paroles ajoutées.'), findsNothing);

    show();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(isUndone, isTrue);
    expect(find.text('Paroles ajoutées.'), findsNothing);
  });
}
