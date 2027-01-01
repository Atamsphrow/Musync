// « Deviner Artiste/Titre » : l'artiste principal et le vrai titre, sans
// parenthèses ni crochets, même quand le modèle en laisse.
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/lyrics/data/ai_filename_reader.dart';

void main() {
  String bare(String v) => AiFilenameReader.bareGuessField(v);

  test('parenthèses, crochets et leur contenu retirés', () {
    expect(bare('Perfect (Official Music Video)'), 'Perfect');
    expect(bare('My Bad [Unreleased] (Lyric Video)'), 'My Bad');
    expect(bare('Lucid Dreams (Remix [Live])'), 'Lucid Dreams');
  });

  test('feat. et soulignés', () {
    expect(bare('Choppa ft. Lil Yachty'), 'Choppa');
    expect(bare('Juice WRLD feat. Halsey'), 'Juice WRLD');
    expect(bare('Tearing_Me_Apart'), 'Tearing Me Apart');
  });

  test('un vrai titre reste tel quel ; vide reste vide', () {
    expect(bare('Not My Responsibility'), 'Not My Responsibility');
    expect(bare('(Intro)'), '');
    expect(bare(''), '');
  });
}
