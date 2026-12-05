// Paroles sur l'écran de verrouillage : la ligne de la notification, la page
// « Veille paroles », et leurs réglages.
import 'dart:math';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_screen.dart';
import 'package:musync/features/player/providers/notification_lyric_line.dart';
import 'package:musync/features/settings/data/playback_settings.dart';

final _synced = SyncedLyrics([
  const LyricLine(timestamp: Duration(seconds: 5), text: 'Première ligne'),
  const LyricLine(timestamp: Duration(seconds: 9), text: '  '),
  const LyricLine(timestamp: Duration(seconds: 12), text: 'Dernière'),
]);

void main() {
  group('ligne dans la notification', () {
    String? line({
      bool enabled = true,
      bool playing = true,
      SyncedLyrics? synced,
      int? index = 0,
    }) =>
        notificationLyricLine(
          enabled: enabled,
          playing: playing,
          synced: synced ?? _synced,
          lineIndex: index,
        );

    test('la ligne en cours pendant la lecture', () {
      expect(line(), 'Première ligne');
      expect(line(index: 2), 'Dernière');
    });

    test('♪ avant la première ligne et sur une ligne vide', () {
      expect(line(index: null), kInstrumentalMark);
      expect(line(index: 1), kInstrumentalMark);
    });

    test('l’artiste revient : option coupée, pause, sans synchro', () {
      expect(line(enabled: false), isNull);
      expect(line(playing: false), isNull);
      expect(
        notificationLyricLine(
          enabled: true,
          playing: true,
          synced: null,
          lineIndex: 0,
        ),
        isNull,
      );
    });
  });

  group('veille paroles', () {
    test('ligne en cours et suivante', () {
      expect(lockLines(_synced, 0), (current: 'Première ligne', next: '♪'));
      expect(lockLines(_synced, 2), (current: 'Dernière', next: null));
      expect(lockLines(_synced, null), (current: '♪', next: 'Première ligne'));
      expect(lockLines(null, 3), (current: '♪', next: null));
    });

    test('mot en cours : le dernier commencé, -1 avant le premier', () {
      const line = LyricLine(
        timestamp: Duration(seconds: 1),
        text: 'un deux',
        words: [
          LyricWord(
            start: Duration(seconds: 1),
            duration: Duration(milliseconds: 400),
            text: 'un',
          ),
          LyricWord(
            start: Duration(seconds: 2),
            duration: Duration(milliseconds: 400),
            text: 'deux',
          ),
        ],
      );
      expect(lockWordIndexAt(line, const Duration(milliseconds: 500)), -1);
      expect(lockWordIndexAt(line, const Duration(milliseconds: 1500)), 0);
      expect(lockWordIndexAt(line, const Duration(seconds: 5)), 1);
    });

    test('mot à mot : les mots dans l’ordre, chantés puis à venir', () {
      const line = LyricLine(
        timestamp: Duration.zero,
        text: 'finish my assists',
        words: [
          LyricWord(start: Duration(seconds: 0), duration: Duration(milliseconds: 300), text: 'finish'),
          LyricWord(start: Duration(seconds: 1), duration: Duration(milliseconds: 300), text: 'my'),
          LyricWord(start: Duration(seconds: 2), duration: Duration(milliseconds: 300), text: 'assists'),
        ],
      );
      const sung = TextStyle(fontSize: 1);
      const unsung = TextStyle(fontSize: 2);
      final spans = lockKaraokeSpans(line, 1, sung: sung, unsung: unsung);
      expect(spans.map((s) => s.text).join(), 'finish my assists');
      expect(spans.map((s) => s.style), [sung, sung, unsung]);
    });

    test('luminosité : faible < moyenne < normale', () {
      expect(lockTextOpacity(0), lessThan(lockTextOpacity(1)));
      expect(lockTextOpacity(1), lessThan(lockTextOpacity(2)));
      expect(lockTextOpacity(9), lockTextOpacity(2));
    });

    test('anti-marquage : quelques pixels seulement', () {
      final random = Random(1);
      for (var i = 0; i < 50; i++) {
        final o = lockBurnInOffset(random);
        expect(o.dx.abs(), lessThanOrEqualTo(12));
        expect(o.dy.abs(), lessThanOrEqualTo(12));
      }
    });
  });

  test('réglages : défauts, aller-retour, valeurs hors choix', () {
    const d = PlaybackSettings();
    expect(d.lyricsInNotification, isFalse);
    expect(d.lockBrightness, 1);
    expect(d.lockShowNext, isTrue);
    expect(d.lockCloseAfterPauseMinutes, 5);

    const s = PlaybackSettings(
      lyricsInNotification: true,
      lockBrightness: 0,
      lockShowNext: false,
      lockCloseAfterPauseMinutes: 10,
    );
    expect(PlaybackSettings.fromJson(s.toJson()), s);
    final odd = PlaybackSettings.fromJson({
      'lockBrightness': 7,
      'lockCloseAfterPauseMinutes': 3,
    });
    expect(odd.lockBrightness, 2);
    expect(odd.lockCloseAfterPauseMinutes, 5);
  });
}
