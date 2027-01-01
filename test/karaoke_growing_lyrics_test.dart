/// PC : les paroles se lisent pendant que Musync les écrit, ou les cale. Celles
/// qui arrivent, au-dessus comme au-dessous, ne déplacent pas ce qu'on lit.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _back = 'Revenir à la ligne en cours (R)';

/// Lines [from] to [to] of a song that has one every five seconds. Some are
/// long enough to take several rows.
GeneratedLyrics _lines(int from, int to, {String name = 'Ligne'}) =>
    GeneratedLyrics(
      WrittenLyrics(
        [
          for (var i = from; i < to; i++)
            SungLine('$name $i${' et la suite' * (i % 4 * 3)}', [
              SungWord(name, 5.0 * i, 5.0 * i + 1),
              SungWord('$i', 5.0 * i + 1, 5.0 * i + 2),
              for (var j = 0; j < i % 4 * 3; j++)
                for (final word in ['et', 'la', 'suite'])
                  SungWord(word, 5.0 * i + 2, 5.0 * i + 3),
            ]),
        ],
        language: 'fr',
        isKnown: false,
      ),
      hadText: false,
    );

/// Twenty lines of a text, one every five seconds: only those in [placed] have
/// their times yet.
GeneratedLyrics _text(Set<int> placed) => GeneratedLyrics(
  WrittenLyrics(
    [
      for (var i = 0; i < 20; i++)
        SungLine('Ligne $i', [
          if (placed.contains(i)) ...[
            SungWord('Ligne', 5.0 * i, 5.0 * i + 1),
            SungWord('$i', 5.0 * i + 1, 5.0 * i + 2),
          ],
        ]),
    ],
    language: 'fr',
    isKnown: true,
  ),
  hadText: true,
);

void main() {
  late ValueNotifier<SyncedLyrics> lyrics;
  late StreamController<int?> current;

  /// The line being sung is told a little after the lyrics have changed: as
  /// long as it is not, what is known is where it was before.
  final position = StateProvider<int?>((ref) => null);

  Future<void> open(WidgetTester tester, SyncedLyrics first, int? line) async {
    tester.view
      ..physicalSize = const Size(700, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    lyrics = ValueNotifier(first);
    current = StreamController.broadcast();
    addTearDown(current.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentLineIndexProvider.overrideWith((ref) {
            ref.watch(position);
            return current.stream;
          }),
          currentWordIndexProvider.overrideWith((ref) => Stream.value(null)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: lyrics,
              builder: (context, shown, _) =>
                  SyncedLyricsView(lyrics: shown, fontSize: 28),
            ),
          ),
        ),
      ),
    );
    current.add(line);
    await tester.pumpAndSettle();
  }

  double heightOf(WidgetTester tester, int line) => tester
      .getCenter(
        find.textContaining(RegExp('^Ligne $line\\b'), findRichText: true),
      )
      .dy;

  /// More was written: the line being sung is told again only later.
  Future<void> write(WidgetTester tester, SyncedLyrics more) async {
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(SyncedLyricsView)),
    );
    lyrics.value = more;
    scope.read(position.notifier).state = more.lines.length;
    await tester.pump();
  }

  /// Lets the timers of the view run out.
  Future<void> finish(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 10));

  Future<void> scroll(WidgetTester tester, double by) async {
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(const Offset(350, 300)));
    await tester.sendEventToBinding(mouse.scroll(Offset(0, by)));
    await tester.pumpAndSettle();
  }

  testWidgets('au-dessous : ce qu’on lit à la main reste là', (tester) async {
    await open(tester, _lines(0, 20), 2);
    await scroll(tester, 700);
    expect(find.text(_back), findsOneWidget);
    final height = heightOf(tester, 7);

    await write(tester, _lines(0, 30));
    expect(heightOf(tester, 7), closeTo(height, 0.5));
    current.add(2);
    await tester.pumpAndSettle();
    expect(heightOf(tester, 7), closeTo(height, 0.5));
    expect(find.text(_back), findsOneWidget);

    // Until the button is pressed.
    await tester.tap(find.text(_back));
    await tester.pumpAndSettle();
    expect(heightOf(tester, 2), closeTo(300, 1));
    expect(find.text(_back), findsNothing);
    await finish(tester);
  });

  testWidgets('au-dessus : la ligne chantée ne bouge pas', (tester) async {
    await open(tester, _lines(30, 45), 5);
    expect(heightOf(tester, 35), closeTo(300, 1));

    await write(tester, _lines(0, 45));
    // Not even for an instant.
    for (var i = 0; i < 4; i++) {
      expect(heightOf(tester, 35), closeTo(300, 1));
      await tester.pump(const Duration(milliseconds: 16));
    }
    current.add(35);
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      expect(heightOf(tester, 35), closeTo(300, 1));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // It goes on from there.
    current.add(36);
    await tester.pumpAndSettle();
    expect(heightOf(tester, 36), closeTo(300, 1));
    await finish(tester);
  });

  testWidgets('au-dessus : ce qu’on lit à la main non plus', (tester) async {
    await open(tester, _lines(30, 60), 2);
    await scroll(tester, 600);
    final height = heightOf(tester, 37);
    await write(tester, _lines(10, 62));
    expect(heightOf(tester, 37), closeTo(height, 0.5));
    current.add(22);
    await tester.pumpAndSettle();
    expect(heightOf(tester, 37), closeTo(height, 0.5));
    expect(find.text(_back), findsOneWidget);
    await finish(tester);
  });

  testWidgets('un autre morceau se suit depuis sa ligne en cours', (
    tester,
  ) async {
    await open(tester, _lines(0, 30), 2);
    await scroll(tester, 700);
    await write(tester, _lines(0, 30, name: 'Vers'));
    current.add(4);
    await tester.pumpAndSettle();
    expect(find.text(_back), findsNothing);
    final line = find.textContaining(RegExp(r'^Vers 4\b'), findRichText: true);
    expect(tester.getCenter(line).dy, closeTo(300, 1));
    await finish(tester);
  });

  group('un texte que Musync cale', () {
    test('est là en entier, et ne s’allume que là où il est calé', () {
      final lyrics = _text({4, 5, 8});
      expect(lyrics.lines.map((line) => line.text), [
        for (var i = 0; i < 20; i++) 'Ligne $i',
      ]);
      expect(
        [
          for (var i = 0; i < 20; i++)
            if (!lyrics.isWaiting(i)) i,
        ],
        [4, 5, 8],
      );
      expect(
        {
          for (var second = 0; second < 600; second++)
            lyrics.getLineAt(Duration(seconds: second)),
        },
        {null, 4, 5, 8},
      );
      expect(lyrics, _text({4, 5, 8}));
      expect(lyrics, isNot(_text({4, 5, 8, 9})));
    });

    testWidgets('ne bouge pas quand d’autres lignes se calent', (tester) async {
      await open(tester, _text({8, 9}), 9);
      expect(heightOf(tester, 9), closeTo(300, 1));
      await write(tester, _text({0, 1, 2, 8, 9, 10, 11}));
      for (var i = 0; i < 4; i++) {
        expect(heightOf(tester, 9), closeTo(300, 1));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Times put right by more than a little are still those of this text.
      await scroll(tester, 200);
      final height = heightOf(tester, 12);
      await write(tester, _text({for (var i = 0; i < 20; i++) i}));
      expect(heightOf(tester, 12), closeTo(height, 0.5));
      expect(find.text(_back), findsOneWidget);
      await finish(tester);
    });

    testWidgets('ses lignes se cliquent une fois calées', (tester) async {
      await open(tester, _text({8, 9}), 9);
      Finder around(int line, Type type) => find.ancestor(
        of: find.textContaining(RegExp('^Ligne $line\\b'), findRichText: true),
        matching: find.byType(type),
      );
      double opacityOf(int line) => tester
          .widget<AnimatedOpacity>(around(line, AnimatedOpacity).first)
          .opacity;
      bool canBeTapped(int line) =>
          tester.widget<InkWell>(around(line, InkWell).first).onTap != null;

      expect((canBeTapped(9), opacityOf(9)), (true, 1));
      expect(canBeTapped(10), isFalse);
      expect(opacityOf(10), lessThan(1));
      await write(tester, _text({8, 9, 10}));
      await tester.pumpAndSettle();
      expect((canBeTapped(10), opacityOf(10)), (true, 1));
      await finish(tester);
    });
  });
}
