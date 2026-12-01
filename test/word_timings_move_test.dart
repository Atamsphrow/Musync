// Les compteurs mot à mot suivent un morceau renommé ou déplacé par l'app.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musync_move'));
  tearDown(() => dir.deleteSync(recursive: true));

  final withWords = SyncedLyrics([
    const LyricLine(
      timestamp: Duration(seconds: 5),
      text: 'bonjour',
      words: [
        LyricWord(
          start: Duration(seconds: 5),
          duration: Duration(milliseconds: 300),
          text: 'bonjour',
        ),
      ],
    ),
  ]);
  final plain = SyncedLyrics([
    const LyricLine(timestamp: Duration(seconds: 5), text: 'bonjour'),
  ]);

  test('les mots suivent le nouveau chemin, et survivent au redémarrage',
      () async {
    final store = LyricsWordTimingsStore(root: dir);
    await store.saveWords('/m/ancien.mp3', withWords);
    await store.save();

    await store.movePath('/m/ancien.mp3', '/m/Artiste - Titre.mp3');

    final reopened = LyricsWordTimingsStore(root: dir);
    final moved = await reopened.attachWords('/m/Artiste - Titre.mp3', plain);
    expect(moved.lines.single.words, isNotEmpty);
    final old = await reopened.attachWords('/m/ancien.mp3', plain);
    expect(old.lines.single.words, isEmpty);
  });

  test('un chemin sans mots : rien ne change', () async {
    final store = LyricsWordTimingsStore(root: dir);
    await store.movePath('/m/rien.mp3', '/m/autre.mp3');
    final res = await store.attachWords('/m/autre.mp3', plain);
    expect(res.lines.single.words, isEmpty);
  });
}
