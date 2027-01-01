// Un champ perd le focus quand le clavier se ferme.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/ui/keyboard_focus_guard.dart';

void main() {
  test('décision : seulement quand le clavier disparaît', () {
    expect(
      KeyboardFocusGuard.keyboardClosed(previousInset: 300, currentInset: 0),
      isTrue,
    );
    expect(
      KeyboardFocusGuard.keyboardClosed(previousInset: 0, currentInset: 300),
      isFalse,
    );
    expect(
      KeyboardFocusGuard.keyboardClosed(previousInset: 300, currentInset: 280),
      isFalse,
    );
  });

  testWidgets('clavier fermé : le champ n’est plus focalisé', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => KeyboardFocusGuard(child: child!),
        home: Scaffold(body: TextField(focusNode: focus)),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    tester.view.viewInsets = FakeViewPadding.zero;
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(focus.hasFocus, isFalse);
  });
}
