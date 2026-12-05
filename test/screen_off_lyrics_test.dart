// Paroles sur l'écran éteint : seulement écran éteint, en lecture, avec
// paroles synchronisées, « Paroles partout » actif, téléphone compatible.
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/bubble/providers/screen_off_lyrics.dart';

final _synced = SyncedLyrics([
  const LyricLine(timestamp: Duration(seconds: 1), text: 'Une ligne'),
]);

void main() {
  bool run({
    bool compatible = true,
    bool everywhere = true,
    bool screenOff = true,
    bool playing = true,
    SyncedLyrics? synced,
    bool noLyrics = false,
  }) =>
      screenOffLyricsShouldRun(
        compatible: compatible,
        everywhere: everywhere,
        screenOff: screenOff,
        playing: playing,
        synced: noLyrics ? null : (synced ?? _synced),
      );

  test('tout réuni : la ligne part sur l’écran éteint', () {
    expect(run(), isTrue);
  });

  test('il manque une condition : rien', () {
    expect(run(compatible: false), isFalse);
    expect(run(everywhere: false), isFalse);
    expect(run(screenOff: false), isFalse);
    expect(run(playing: false), isFalse);
    expect(run(noLyrics: true), isFalse);
  });

  group('texte de la bande', () {
    final long = SyncedLyrics([
      const LyricLine(timestamp: Duration(seconds: 2), text: 'Court'),
      const LyricLine(
        timestamp: Duration(seconds: 10),
        text: 'I forgot to trip, you forgot to finish my assists',
      ),
      const LyricLine(timestamp: Duration(seconds: 20), text: ''),
    ]);

    test('♪ avant la première ligne et sur une ligne vide', () {
      expect(screenOffText(long, const Duration(seconds: 1)), '♪');
      expect(screenOffText(long, const Duration(seconds: 21)), '♪');
    });

    test('ligne courte telle quelle', () {
      expect(screenOffText(long, const Duration(seconds: 3)), 'Court');
    });

    test('ligne longue : première moitié, puis seconde à mi-chemin', () {
      final first = screenOffText(long, const Duration(seconds: 11));
      final second = screenOffText(long, const Duration(seconds: 16));
      expect(first, endsWith(' …'));
      expect(second, startsWith('… '));
      expect(first.length, lessThanOrEqualTo(kScreenOffMaxChars + 2));
      expect(
        '${first.replaceAll(' …', '')} ${second.replaceAll('… ', '')}',
        'I forgot to trip, you forgot to finish my assists',
      );
    });
  });
}
