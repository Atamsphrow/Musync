// La bulle, telle qu'elle est dessinée : d'une ligne à l'autre, rien ne
// déborde et l'ancienne laisse la place.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/bubble/data/bubble_payload.dart';
import 'package:musync/features/bubble/data/bubble_sizing.dart';
import 'package:musync/features/bubble/ui/lyrics_bubble.dart';

const _channel = BasicMessageChannel<Object?>(
  'x-slayer/overlay_messenger',
  JSONMessageCodec(),
);

void main() {
  const texts = ['Une', 'Deux', 'Trois', 'Quatre'];
  const width = 300;

  Future<void> send(WidgetTester tester, int index, {int lines = 3}) async {
    final payload = BubblePayload(
      previous: index == 0 ? '' : texts[index - 1],
      current: texts[index],
      next: index + 1 < texts.length ? texts[index + 1] : '',
      lines: lines,
      widthDp: width,
      songId: '7',
      activeIndex: index,
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMessage(payload.encode()),
      (_) {},
    );
    await tester.pump();
  }

  for (final lines in [1, 2, 3]) {
    testWidgets('$lines ligne(s) : l’ancienne s’en va, rien ne déborde', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = Size(
          width.toDouble(),
          bubbleHeightForActiveLines(lines, 1).toDouble(),
        );
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const LyricsBubbleApp());
      await send(tester, 1, lines: lines);
      await tester.pumpAndSettle();
      expect(find.text('Deux'), findsOneWidget);
      final place = tester.getCenter(find.text('Deux'));

      await send(tester, 2, lines: lines);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('Une'), findsNothing);
      expect(find.text('Trois'), findsOneWidget);
      expect(tester.getCenter(find.text('Trois')).dy, place.dy);
      expect(find.text('Deux'), lines == 3 ? findsOneWidget : findsNothing);
      expect(find.text('Quatre'), lines >= 2 ? findsOneWidget : findsNothing);
    });
  }
}
