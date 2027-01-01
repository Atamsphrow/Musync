// Files d'attente automatiques : chaque liste jouée est gardée sous son nom,
// sans doublon, et seules les 10 dernières automatiques restent.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/ui/library_screen.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/data/named_queue.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Song _song(int id) => Song(
  id: id,
  title: 'T$id',
  artist: 'A',
  album: '',
  duration: 1000,
  filePath: '/x/$id.mp3',
);

class _IdlePlayer extends AudioPlayerService {
  @override
  List<Song> get queue => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('nom de liste de la bibliothèque', () {
    expect(
      libraryQueueName(tab: LyricsStatus.synced, wordsOnly: false, query: ''),
      'Synchronisées',
    );
    expect(
      libraryQueueName(tab: LyricsStatus.synced, wordsOnly: true, query: ''),
      'Mot à mot',
    );
    expect(
      libraryQueueName(
        tab: LyricsStatus.synced,
        wordsOnly: true,
        query: ' juice ',
      ),
      'Mot à mot juice',
    );
    expect(
      libraryQueueName(tab: LyricsStatus.plain, wordsOnly: false, query: 'x'),
      'Simples x',
    );
  });

  test('élagage : les plus anciennes automatiques partent, jamais les autres',
      () {
    final queues = [
      const NamedQueue(id: 'user', name: 'Ma file'),
      for (var i = 0; i < 12; i++)
        NamedQueue(id: 'a$i', name: 'Auto $i', auto: true),
    ];
    final kept = pruneAutoQueues(queues, keep: 'a0');
    expect(kept.where((q) => q.auto), hasLength(kMaxAutoQueues));
    expect(kept.map((q) => q.id), contains('user'));
    expect(kept.map((q) => q.id), contains('a0')); // protégée
    expect(kept.map((q) => q.id), isNot(contains('a1')));
    expect(kept.map((q) => q.id), isNot(contains('a2')));
  });

  group('remember', () {
    late ProviderContainer c;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      c = ProviderContainer(
        overrides: [audioPlayerServiceProvider.overrideWithValue(_IdlePlayer())],
      );
      addTearDown(c.dispose);
      c.read(namedQueuesProvider);
    });

    List<NamedQueue> autos() =>
        c.read(namedQueuesProvider).queues.where((q) => q.auto).toList();

    test('nouvelle liste : file automatique nommée, active', () async {
      final ctl = c.read(namedQueuesProvider.notifier);
      await ctl.remember('Synchronisées', [_song(1), _song(2)], index: 1);
      final state = c.read(namedQueuesProvider);
      expect(autos().single.name, 'Synchronisées');
      expect(autos().single.currentIndex, 1);
      expect(state.activeId, autos().single.id);
    });

    test('mêmes morceaux : pas de doublon ; même nom : remplacée', () async {
      final ctl = c.read(namedQueuesProvider.notifier);
      await ctl.remember('Récents', [_song(1), _song(2)]);
      await ctl.remember('Autre nom', [_song(2), _song(1)]);
      expect(autos(), hasLength(1));
      await ctl.remember('Récents', [_song(3)]);
      expect(autos(), hasLength(1));
      expect(autos().single.songs.single.id, 3);
    });

    test('au plus 10 automatiques, la plus ancienne part', () async {
      final ctl = c.read(namedQueuesProvider.notifier);
      for (var i = 0; i < 12; i++) {
        await ctl.remember('Liste $i', [_song(100 + i)]);
      }
      expect(autos(), hasLength(kMaxAutoQueues));
      expect(autos().first.name, 'Liste 2');
      expect(autos().last.name, 'Liste 11');
    });
  });
}
