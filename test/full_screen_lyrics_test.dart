/// PC : en plein écran, « Revenir à la ligne en cours » reste à portée de la
/// souris, que les commandes et le bandeau des paroles soient là ou non.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/desktop/ui/karaoke_view.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_strip.dart';

import 'desktop_shell_harness.dart';

class _Karaoke extends KaraokeNotifier {
  _Karaoke(this.lyrics);

  final LyricsStage? lyrics;

  @override
  KaraokeState build() => KaraokeState(lyrics: lyrics);
}

void main() {
  setUp(() => debugIsDesktopOverride = true);
  tearDown(() => debugIsDesktopOverride = null);

  final back = find.widgetWithText(FilledButton, 'Revenir à la ligne en cours');
  final pause = find.descendant(
    of: find.byType(KaraokeView),
    matching: find.byIcon(Icons.pause),
  );

  /// The full screen, with the lyrics scrolled by hand and the mouse still.
  Future<TestGesture> open(
    WidgetTester tester, {
    LyricsStage? lyrics,
    Size size = const Size(1366, 768),
  }) async {
    await pumpDesktop(
      tester,
      size: size,
      overrides: [karaokeProvider.overrideWith(() => _Karaoke(lyrics))],
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.f11);
    await settle(tester);
    final middle = size.center(Offset.zero);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: middle);
    final wheel = TestPointer(9, PointerDeviceKind.mouse)..hover(middle);
    await tester.sendEventToBinding(wheel.scroll(const Offset(0, 300)));
    await tester.pump(KaraokeView.idleAfter);
    await tester.pump(const Duration(milliseconds: 300));
    expect(back, findsOneWidget);
    return mouse;
  }

  Future<void> finish(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 10));

  for (final (name, stage) in <(String, LyricsStage?)>[
    ('rien d’autre', null),
    ('les paroles qui s’écrivent', const ListeningAlong(0.4)),
    ('un échec', const LyricsFailed(WorkFailure.model, 'Le modèle manque.')),
  ]) {
    testWidgets('la souris atteint le bouton, avec $name', (tester) async {
      final mouse = await open(tester, lyrics: stage);
      final place = tester.getRect(back);

      // La souris s'en approche : les commandes arrivent.
      await mouse.moveTo(place.center + const Offset(0, 5));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(pause.hitTestable(), findsOneWidget);
      expect(tester.getRect(back), place, reason: 'il ne s’en va pas');
      expect(back.hitTestable(), findsOneWidget);
      expect(place.overlaps(tester.getRect(pause)), isFalse);
      final strip = find.descendant(
        of: find.byType(KaraokeView),
        matching: find.byType(KaraokeStrip),
      );
      expect(strip, stage == null ? findsNothing : findsOneWidget);
      if (stage != null) {
        expect(place.overlaps(tester.getRect(strip)), isFalse);
      }

      await mouse.down(place.center);
      await mouse.up();
      await settle(tester);
      expect(back, findsNothing);
      await finish(tester);
    });
  }
}
