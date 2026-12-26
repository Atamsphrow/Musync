// « !lance la chanson qui dit … » : la tournure est retirée, et le vers est
// cherché dans les paroles quand le titre et l'artiste ne donnent rien.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/ai_assistant/data/ai_tool.dart';
import 'package:musync/features/library/data/lyrics_text_index.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';

Song _song(int id, String title) => Song(
  id: id,
  title: title,
  artist: 'A',
  album: 'B',
  duration: 1000,
  filePath: '/m/$id.mp3',
);

void main() {
  test('tournure d’annonce et guillemets retirés', () {
    expect(verseQuery('la chanson qui dit « le soleil se lève »'),
        'le soleil se lève');
    expect(verseQuery('Le son qui fait "baby baby"'), 'baby baby');
    expect(verseQuery('Perfect'), 'Perfect');
  });

  test('vers trouvé dans les paroles, hors morceaux déjà trouvés', () async {
    final songs = [_song(1, 'Un'), _song(2, 'Deux')];
    final container = ProviderContainer(
      overrides: [
        lyricsSearchIndexProvider.overrideWith(
          (ref) async => {
            '/m/1.mp3': LyricsTextEntry.fromLines(1, ['Le soleil se lève']),
            '/m/2.mp3': LyricsTextEntry.fromLines(1, ['Le soleil se lève aussi']),
          },
        ),
      ],
    );
    addTearDown(container.dispose);
    final found = FutureProvider(
      (ref) => lyricsMatches(
        ref,
        songs,
        'la chanson qui dit le soleil se lève',
        already: [songs.first],
      ),
    );
    final result = await container.read(found.future);
    expect(result.keys.map((s) => s.id), [2]);
    expect(result.values.single, 'Le soleil se lève aussi');
  });
}
