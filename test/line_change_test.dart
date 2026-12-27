// Le passage d'une ligne à la suivante là où une seule se montre à la fois.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/ui/line_change.dart';

/// Counts how many times a line was built from scratch.
class _Line extends StatefulWidget {
  const _Line(this.text, this.born);

  final String text;
  final List<String> born;

  @override
  State<_Line> createState() => _LineState();
}

class _LineState extends State<_Line> {
  @override
  void initState() {
    super.initState();
    widget.born.add(widget.text);
  }

  @override
  Widget build(BuildContext context) => Text(widget.text);
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    Object id,
    Widget child, {
    bool disableAnimations = false,
  }) => tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 300,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [LineChange(id: id, child: child)],
            ),
          ),
        ),
      ),
    ),
  );

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  testWidgets('l’ancienne monte et s’efface, la nouvelle prend sa place', (
    tester,
  ) async {
    await pump(tester, 1, const Text('Une'));
    final place = top(tester, 'Une');
    await pump(tester, 2, const Text('Deux'));
    await tester.pump(const Duration(milliseconds: 90));
    expect(top(tester, 'Une'), lessThan(place));
    expect(top(tester, 'Deux'), greaterThan(place));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(find.text('Une'), findsNothing);
    await tester.pumpAndSettle();
    expect(top(tester, 'Deux'), place);
  });

  testWidgets('la même ligne, mot après mot, ne bouge pas', (tester) async {
    await pump(tester, 1, const Text('Une'));
    await pump(tester, 1, const Text('Une ligne'));
    expect(find.text('Une'), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('seule la nouvelle compte pour la hauteur', (tester) async {
    await pump(tester, 1, const Text('Une\nsur\ntrois'));
    final tall = tester.getSize(find.byType(LineChange)).height;
    await pump(tester, 2, const Text('Deux'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getSize(find.byType(LineChange)).height, tall / 3);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
  });

  testWidgets('en partant, une ligne garde son mouvement', (tester) async {
    final born = <String>[];
    await pump(tester, 1, _Line('Une', born));
    await pump(tester, 2, _Line('Deux', born));
    await tester.pump(const Duration(milliseconds: 50));
    await pump(tester, 3, _Line('Trois', born));
    await tester.pumpAndSettle();
    expect(born, ['Une', 'Deux', 'Trois']);
  });

  testWidgets('sans animations dans le système, rien ne glisse', (
    tester,
  ) async {
    await pump(tester, 1, const Text('Une'), disableAnimations: true);
    final place = top(tester, 'Une');
    await pump(tester, 2, const Text('Deux'), disableAnimations: true);
    await tester.pump(const Duration(milliseconds: 60));
    expect(top(tester, 'Deux'), place);
    await tester.pumpAndSettle();
  });
}
