// Nettoyage des titres : ce que les règles proposent, et ce qu'elles
// laissent tranquille.
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/data/tag_cleanup.dart';

Song _song(String title, String artist, String file) => Song(
  id: 1,
  title: title,
  artist: artist,
  album: 'B',
  duration: 1000,
  filePath: '/Music/$file',
);

void main() {
  test('« Artiste - Titre (Official Music Video) », artiste inconnu', () {
    final p = proposeTagCleanup(
      _song(
        'Ed Sheeran - Perfect (Official Music Video)',
        MusicScanner.unknownArtist,
        'Ed Sheeran - Perfect (Official Music Video).mp3',
      ),
    )!;
    expect(p.newTitle, 'Perfect');
    expect(p.newArtist, 'Ed Sheeran');
  });

  test('titre tiré du titre même quand le nom de fichier ne dit rien', () {
    final p = proposeTagCleanup(
      _song(
        'Ed Sheeran - Perfect (Official Music Video)',
        MusicScanner.unknownArtist,
        'track01.mp3',
      ),
    )!;
    expect(p.newTitle, 'Perfect');
    expect(p.newArtist, 'Ed Sheeran');
  });

  test('décoration de téléchargeur retirée, artiste réel gardé', () {
    final p = proposeTagCleanup(
      _song(
        'Juice_WRLD_-_My_Bad_(Lyric_Video)_[Unreleased](256k)',
        'Juice WRLD',
        'Juice_WRLD_-_My_Bad_(Lyric_Video)_[Unreleased](256k).mp3',
      ),
    )!;
    expect(p.newTitle, contains('My Bad'));
    expect(p.newTitle, isNot(contains('256k')));
    expect(p.artist, isNull);
  });

  test('tags propres : rien à proposer', () {
    expect(
      proposeTagCleanup(_song('Perfect', 'Ed Sheeran', 'Perfect.mp3')),
      isNull,
    );
    expect(
      proposeTagCleanup(_song('Vol. 2', 'Artiste', 'Vol. 2.mp3')),
      isNull,
    );
  });

  test('jamais un artiste « inconnu » écrit', () {
    final p = proposeTagCleanup(
      _song('Perfect (Official Video)', MusicScanner.unknownArtist, 'x.mp3'),
    );
    expect(p?.artist, isNull);
  });

  test('copyWith : une valeur ramenée à l’existant ne change plus rien', () {
    final p = proposeTagCleanup(
      _song('A - B (Lyrics)', MusicScanner.unknownArtist, 'A - B (Lyrics).mp3'),
    )!;
    final edited = p.copyWith(title: 'A - B (Lyrics)', artist: 'Moi');
    expect(edited.title, isNull);
    expect(edited.artist, 'Moi');
  });
}
