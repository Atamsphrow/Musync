// Les compteurs mot à mot vivent dans lyrics_word_timings.json (jamais dans
// le fichier audio). Modifier le texte d'une ligne ne doit faire perdre que
// les mots de CETTE ligne, pas ceux de toute la chanson.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

LyricLine _line(int sec, String text, {bool words = true}) {
  final parts = text.split(' ');
  return LyricLine(
    timestamp: Duration(seconds: sec),
    text: text,
    words: words
        ? [
            for (var i = 0; i < parts.length; i++)
              LyricWord(
                start: Duration(seconds: sec, milliseconds: i * 200),
                duration: const Duration(milliseconds: 200),
                text: parts[i],
              ),
          ]
        : const [],
  );
}

SyncedLyrics _plain(List<LyricLine> lines) => SyncedLyrics([
  for (final l in lines) LyricLine(timestamp: l.timestamp, text: l.text),
]);

bool _hasWords(SyncedLyrics s, String text) =>
    s.lines.firstWhere((l) => l.text == text).words.isNotEmpty;

void main() {
  late Directory dir;
  late LyricsWordTimingsStore store;
  const path = '/m/song.mp3';

  setUp(() {
    dir = Directory.systemTemp.createTempSync('musync_words');
    store = LyricsWordTimingsStore(root: dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  final original = SyncedLyrics([
    _line(10, 'un deux trois'),
    _line(20, 'quatre cinq'),
    _line(30, 'six sept huit'),
  ]);

  test('une ligne modifiée ne fait perdre que ses propres mots', () async {
    await store.saveWords(path, original);
    final edited = _plain([
      _line(10, 'un deux trois'),
      _line(20, 'quatre cinq six'), // modifiée (ailleurs, ou à la main)
      _line(30, 'six sept huit'),
    ]);
    final attached = await store.attachWords(path, edited);
    expect(_hasWords(attached, 'un deux trois'), isTrue);
    expect(_hasWords(attached, 'quatre cinq six'), isFalse);
    expect(_hasWords(attached, 'six sept huit'), isTrue);
  });

  test('une ligne ajoutée en tête ne décale pas les mots', () async {
    await store.saveWords(path, original);
    final edited = _plain([
      _line(5, 'intro'),
      ...original.lines,
    ]);
    final attached = await store.attachWords(path, edited);
    expect(_hasWords(attached, 'intro'), isFalse);
    expect(_hasWords(attached, 'un deux trois'), isTrue);
    expect(_hasWords(attached, 'six sept huit'), isTrue);
    // Les mots suivent leur ligne, à son heure.
    final line = attached.lines.firstWhere((l) => l.text == 'quatre cinq');
    expect(line.words.first.start, const Duration(seconds: 20));
  });

  test('un refrain répété garde ses mots aux deux endroits', () async {
    final chorus = SyncedLyrics([
      _line(10, 'na na na'),
      _line(20, 'couplet'),
      _line(30, 'na na na'),
    ]);
    await store.saveWords(path, chorus);
    final edited = _plain([
      _line(10, 'na na na'),
      _line(20, 'couplet corrigé'),
      _line(30, 'na na na'),
    ]);
    final attached = await store.attachWords(path, edited);
    expect(attached.lines[0].words, isNotEmpty);
    expect(attached.lines[1].words, isEmpty);
    expect(attached.lines[2].words, isNotEmpty);
  });

  test('une sauvegarde où une ligne a perdu ses mots garde les autres', () async {
    await store.saveWords(path, original);
    // L'éditeur sauve : une ligne réécrite (sans mots), les autres avec.
    final saved = SyncedLyrics([
      _line(10, 'un deux trois'),
      _line(20, 'quatre et cinq', words: false),
      _line(30, 'six sept huit', words: false),
    ]);
    await store.saveWords(path, saved);
    final attached = await store.attachWords(path, _plain(saved.lines));
    expect(_hasWords(attached, 'un deux trois'), isTrue);
    // Non modifiée, juste sauvée sans ses mots : elle les retrouve.
    expect(_hasWords(attached, 'six sept huit'), isTrue);
  });

  test('un texte de ligne sans le chœur garde quand même ses mots', () async {
    final withBacking = SyncedLyrics([
      LyricLine(
        timestamp: const Duration(seconds: 10),
        text: 'yeah ooh',
        words: const [
          LyricWord(start: Duration(seconds: 10), duration: Duration(milliseconds: 200), text: 'yeah'),
          LyricWord(start: Duration(seconds: 10, milliseconds: 200), duration: Duration(milliseconds: 200), text: 'ooh', isBackground: true),
        ],
      ),
      _line(20, 'deux'),
    ]);
    await store.saveWords(path, withBacking);
    final attached = await store.attachWords(
      path,
      _plain([_line(10, 'yeah'), _line(21, 'deux bis')]),
    );
    expect(attached.lines[0].words, hasLength(2));
  });
}
