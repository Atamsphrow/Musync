// Le changement de ligne : la ligne chantée s'allume, l'ancienne s'éteint,
// et rien d'autre ne bouge.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/ui/widgets/karaoke_animated_line.dart';
import 'package:musync/features/player/ui/widgets/lyric_row.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';

/// Only letters the tests' own font has: the others are measured otherwise.
const _text = 'Une saison qui ne vit que dans le Nord du pays';

LyricLine _line() => LyricLine(
  text: _text,
  timestamp: Duration.zero,
  words: [
    for (final (i, word) in _text.split(' ').indexed)
      LyricWord(
        start: Duration(milliseconds: 300 * i),
        duration: const Duration(milliseconds: 280),
        text: word,
      ),
  ],
);

void main() {
  Future<void> pump(
    WidgetTester tester, {
    required bool isCurrent,
    int wordIndex = -1,
    LyricsAppearance appearance = const LyricsAppearance(),
    bool disableAnimations = false,
  }) => tester.pumpWidget(
    ProviderScope(
      overrides: [
        lyricPositionProvider.overrideWith(
          (ref) => Stream.value(const Duration(milliseconds: 700)),
        ),
      ],
      child: MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: Center(
            child: SizedBox(
              width: 370,
              child: LyricRow(
                line: _line(),
                isCurrent: isCurrent,
                wordIndex: wordIndex,
                appearance: appearance,
                baseStyle: const TextStyle(fontSize: 24),
                smallSize: 12,
                hasDuet: false,
                onSeek: (_) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Size textSize(WidgetTester tester) =>
      tester.getSize(find.byType(RichText).first);

  double scale(WidgetTester tester) => tester
      .widget<Transform>(
        find
            .descendant(
              of: find.byType(LyricRow),
              matching: find.byType(Transform),
            )
            .first,
      )
      .transform
      .storage
      .first;

  Color? colorOf(WidgetTester tester) =>
      tester.widget<Text>(find.byType(Text).first).style?.color;

  testWidgets('la ligne garde sa taille et ses retours, chantée ou non', (
    tester,
  ) async {
    for (final appearance in [
      const LyricsAppearance(),
      for (final style in KaraokeAnimationStyle.values)
        LyricsAppearance(karaokeAnimations: true, karaokeAnimationStyle: style),
    ]) {
      await pump(tester, isCurrent: false, appearance: appearance);
      await tester.pumpAndSettle();
      final resting = textSize(tester);
      for (var word = -1; word < 10; word++) {
        await pump(
          tester,
          isCurrent: true,
          wordIndex: word,
          appearance: appearance,
        );
        await tester.pump(LyricRow.lightsUp);
        await tester.pump();
        expect(
          textSize(tester),
          resting,
          reason: '${appearance.karaokeAnimationStyle}, mot $word',
        );
      }
    }
  });

  testWidgets('elle s’allume vite et s’éteint doucement', (tester) async {
    await pump(tester, isCurrent: false);
    final dark = colorOf(tester);
    expect(scale(tester), lessThan(1));

    await pump(tester, isCurrent: true);
    await tester.pump(LyricRow.lightsUp);
    await tester.pump();
    final lit = colorOf(tester);
    expect(scale(tester), 1);
    expect(lit!.a, greaterThan(dark!.a));

    await pump(tester, isCurrent: false);
    await tester.pump(LyricRow.lightsUp);
    expect(colorOf(tester), isNot(dark));
    expect(colorOf(tester), isNot(lit));
    await tester.pumpAndSettle();
    expect(colorOf(tester), dark);
  });

  testWidgets('en balayage, elle finit son mouvement en s’éteignant', (
    tester,
  ) async {
    const swept = LyricsAppearance(
      karaokeAnimations: true,
      karaokeAnimationStyle: KaraokeAnimationStyle.sweep,
    );
    await pump(tester, isCurrent: true, wordIndex: 9, appearance: swept);
    await tester.pumpAndSettle();
    await pump(tester, isCurrent: false, appearance: swept);
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester
          .widget<AnimatedKaraokeLine>(find.byType(AnimatedKaraokeLine))
          .wordIndex,
      9,
    );
    await tester.pumpAndSettle();
    expect(find.byType(AnimatedKaraokeLine), findsNothing);
  });

  testWidgets('sans animations dans le système, rien ne grandit', (
    tester,
  ) async {
    await pump(tester, isCurrent: false, disableAnimations: true);
    expect(scale(tester), 1);
    await pump(tester, isCurrent: true, disableAnimations: true);
    await tester.pump();
    expect(scale(tester), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  group('la vue', () {
    Future<ScrollController> pumpView(
      WidgetTester tester, {
      required Stream<int?> index,
      required Duration every,
      LyricsAppearance? appearance,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentLineIndexProvider.overrideWith((ref) => index),
            currentWordIndexProvider.overrideWith((ref) => Stream.value(null)),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SyncedLyricsView(
                lyrics: SyncedLyrics([
                  for (var i = 0; i < 40; i++)
                    LyricLine(text: 'Ligne $i', timestamp: every * i),
                ]),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<ListView>(find.byType(ListView)).controller!;
    }

    testWidgets('la liste glisse assez lentement pour que l’œil la suive', (
      tester,
    ) async {
      final list = await pumpView(
        tester,
        index: Stream.fromFutures([
          Future.value(20),
          Future.delayed(const Duration(seconds: 5), () => 21),
        ]),
        every: const Duration(seconds: 4),
      );
      final from = list.offset;
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 280));
      expect(list.offset, greaterThan(from));
      expect(list.offset, lessThan(from + 56));
      await tester.pumpAndSettle();
      expect(list.offset, moreOrLessEquals(from + 56));
    });

    testWidgets('des lignes rapides : elle est en place avant la suivante', (
      tester,
    ) async {
      const every = Duration(milliseconds: 400);
      final list = await pumpView(
        tester,
        index: Stream.fromFutures([
          Future.value(20),
          Future.delayed(const Duration(seconds: 5), () => 21),
        ]),
        every: every,
      );
      final from = list.offset;
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      await tester.pump();
      await tester.pump(every);
      expect(list.offset, moreOrLessEquals(from + 56));
      await tester.pumpAndSettle();
    });
  });
}
