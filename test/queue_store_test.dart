// The named-queues store: one corrupt entry must not wipe every queue.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/named_queue.dart';
import 'package:musync/features/player/data/queue_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Song song(int id, String path) => Song(
  id: id,
  title: 'Titre $id',
  artist: 'Artiste',
  album: 'Album',
  duration: 60000,
  filePath: path,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a corrupt entry is dropped, the valid queues survive', () async {
    final good = NamedQueue(
      id: 'q1',
      name: 'Bonne file',
      songs: [song(1, '/a.mp3')],
    );
    // Wrong-typed fields: `id` as an int throws inside `fromJson`
    // (`as String?`), which used to abort the whole loop and drop every
    // queue.
    final corrupt = {'id': 123, 'name': 'Cassée', 'songs': []};
    SharedPreferences.setMockInitialValues({
      'named_queues_v1': jsonEncode([good.toJson(), corrupt]),
      'named_queues_active_v1': 'q1',
    });

    final loaded = await QueueStore().load();

    expect(loaded.queues.map((q) => q.id).toList(), ['q1']);
    expect(loaded.activeId, 'q1');
  });

  test('a corrupt document still reads as empty', () async {
    SharedPreferences.setMockInitialValues({
      'named_queues_v1': 'not json{',
    });

    final loaded = await QueueStore().load();

    expect(loaded.queues, isEmpty);
  });

  test('save then load round-trips', () async {
    SharedPreferences.setMockInitialValues({});
    final store = QueueStore();
    final queues = [
      NamedQueue(
        id: 'q1',
        name: 'Première',
        songs: [song(1, '/a.mp3'), song(2, '/b.mp3')],
        currentIndex: 1,
      ),
    ];
    await store.save(queues, 'q1');

    final loaded = await store.load();

    expect(loaded.queues.length, 1);
    expect(loaded.queues.first.name, 'Première');
    expect(loaded.queues.first.currentIndex, 1);
    expect(loaded.activeId, 'q1');
  });

  group('dossier', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('musync_queues');
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(() => root.deleteSync(recursive: true));

    File songsFile(String id) => File('${root.path}/queues/songs_$id.json');

    NamedQueue queue(String id, {int at = 0}) => NamedQueue(
      id: id,
      name: 'File $id',
      songs: [song(1, '/$id/a.mp3'), song(2, '/$id/b.mp3')],
      currentIndex: at,
      auto: true,
    );

    test('l’ancien enregistrement est repris puis retiré', () async {
      SharedPreferences.setMockInitialValues({
        'named_queues_v1': jsonEncode([queue('q1', at: 1).toJson()]),
        'named_queues_active_v1': 'q1',
      });
      await QueueStore(root: root).load();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('named_queues_v1'), isFalse);

      final again = await QueueStore(root: root).load();
      expect(again.activeId, 'q1');
      expect(again.queues.single.currentIndex, 1);
      expect(again.queues.single.auto, isTrue);
      expect(again.queues.single.songs.last.filePath, '/q1/b.mp3');
    });

    test('changer de morceau ne réécrit pas les listes', () async {
      final store = QueueStore(root: root);
      final q = queue('q1');
      await store.save([q], 'q1');
      songsFile('q1').writeAsStringSync('témoin');
      await store.save([q.copyWith(currentIndex: 1)], 'q1');
      expect(songsFile('q1').readAsStringSync(), 'témoin');

      // Une nouvelle liste, elle, est écrite.
      await store.save([q.copyWith(songs: List.of(q.songs))], 'q1');
      expect(songsFile('q1').readAsStringSync(), isNot('témoin'));
    });

    test('une file supprimée part du disque', () async {
      final store = QueueStore(root: root);
      final q1 = queue('q1');
      await store.save([q1, queue('q2')], 'q1');
      await store.save([q1], 'q1');
      expect(songsFile('q2').existsSync(), isFalse);
      expect((await QueueStore(root: root).load()).queues, hasLength(1));
    });

    test('une liste abîmée ne touche pas les autres files', () async {
      await QueueStore(root: root).save([queue('q1'), queue('q2')], 'q1');
      songsFile('q1').writeAsStringSync('{');
      final loaded = await QueueStore(root: root).load();
      expect(loaded.queues.map((q) => q.length), [0, 2]);
    });
  });
}
