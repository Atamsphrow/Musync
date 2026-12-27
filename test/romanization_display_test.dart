// « Romanisation » : les paroles lues à la place des paroles écrites, dans
// tous les affichages, et jamais dans ce qui s'enregistre.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/lyrics/romanization/romanization_provider.dart';
import 'package:musync/features/lyrics/romanization/romanizer.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';

import 'desktop_shell_harness.dart';

const _written = ['今日は学校へ行った', '君が好き', 'I love you'];
const _read = ['kyō wa gakkō e itta', 'kimi ga suki', 'I love you'];

final _lyrics = SyncedLyrics([
  for (final (i, text) in _written.indexed)
    LyricLine(
      text: text,
      timestamp: Duration(seconds: i * 60),
    ),
]);

class _Appearance extends LyricsAppearanceNotifier {
  @override
  LyricsAppearance build() => const LyricsAppearance();

  void romanize({required bool on}) =>
      state = state.copyWith(romanizeLyrics: on);
}

void main() {
  final japanese = japaneseRomanizer(
    File('assets/romanization/ja.gz').readAsBytesSync(),
  );
  final song = demoSongs(1).single;

  List<Override> overrides() => [
    lyricsAppearanceProvider.overrideWith(_Appearance.new),
    romanizerProvider.overrideWith((ref, table) async {
      expect(table, ReadingTable.japanese);
      return japanese;
    }),
    currentLyricsProvider.overrideWith(
      (ref) async => (song: song, synced: _lyrics, unsynced: null),
    ),
    currentLineIndexProvider.overrideWith((ref) => Stream.value(1)),
    currentWordIndexProvider.overrideWith((ref) => Stream.value(null)),
  ];

  testWidgets('la vue des paroles change tout entière, puis revient', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          home: Scaffold(body: SyncedLyricsView(lyrics: _lyrics)),
        ),
      ),
    );
    await settle(tester);
    void shows(List<String> shown, List<String> hidden) {
      for (final line in shown) {
        expect(find.textContaining(line, findRichText: true), findsOneWidget);
      }
      for (final line in hidden) {
        expect(find.textContaining(line, findRichText: true), findsNothing);
      }
    }

    shows(_written, _read.take(2).toList());

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SyncedLyricsView)),
    );
    final appearance =
        container.read(lyricsAppearanceProvider.notifier) as _Appearance;
    appearance.romanize(on: true);
    await settle(tester);
    shows(_read, _written.take(2).toList());

    appearance.romanize(on: false);
    await settle(tester);
    shows(_written, _read.take(2).toList());
  });

  testWidgets('la fenêtre flottante, la bulle et le verrouillage aussi', (
    tester,
  ) async {
    final container = await tester.runAsync(() async {
      final container = ProviderContainer(
        overrides: [
          ...overrides(),
          audioPlayerServiceProvider.overrideWithValue(
            FakePlayer(song: song, songs: [song]),
          ),
        ],
      );
      container
        ..listen(shownLyricsProvider, (_, _) {})
        ..listen(floatingLyricsContentProvider, (_, _) {});
      (container.read(lyricsAppearanceProvider.notifier) as _Appearance)
          .romanize(on: true);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      return container;
    });
    addTearDown(container!.dispose);

    final shown = container.read(shownLyricsProvider);
    expect(shown.song, song);
    expect(shown.synced!.lines.map((it) => it.text), _read);
    final floating = container.read(floatingLyricsContentProvider);
    expect(floating.line, _read[1]);
    expect(floating.next, _read[2]);
    // What the editor, the nudge sheet and the exports read.
    final own = container.read(currentLyricsProvider).value!.synced!;
    expect(own.lines.map((it) => it.text), _written);
  });

  test('éteinte au départ, et l’ancien réglage n’en allume rien', () {
    expect(const LyricsAppearance().romanizeLyrics, isFalse);
    expect(
      LyricsAppearance.fromJson({'showRomanization': true}).romanizeLyrics,
      isFalse,
    );
    final on = const LyricsAppearance().copyWith(romanizeLyrics: true);
    expect(LyricsAppearance.fromJson(on.toJson()), on);
  });
}
