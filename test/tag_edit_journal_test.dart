// L'annulation durable du nettoyage et des pochettes : enregistrée avant
// l'écriture, relue après un redémarrage, prudente avec ce qui a changé.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/id3_writer.dart';
import 'package:musync/core/id3/tag_edit_journal.dart';
import 'package:musync/core/id3/tag_metadata.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/tag_edit_undo.dart';
import 'package:musync/features/settings/providers/backup_provider.dart';
import 'package:musync/features/settings/ui/backup_tab.dart';

class _Songs extends SongListNotifier {
  _Songs(this.songs);
  final List<Song> songs;
  @override
  Future<List<Song>> build() async => songs;
}

Song _song(int id, String path) => Song(
  id: id,
  title: 'T$id',
  artist: 'A',
  album: '',
  duration: 1000,
  filePath: path,
);

TagEdit _title(int id, String path, String before, String after) => TagEdit(
  songId: id,
  filePath: path,
  oldTitle: before,
  newTitle: after,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('musync_journal'));
  tearDown(() => root.deleteSync(recursive: true));

  ProviderContainer container(List<Song> songs) {
    final c = ProviderContainer(
      overrides: [
        songListProvider.overrideWith(() => _Songs(songs)),
        tagEditJournalProvider.overrideWithValue(TagEditJournal(root: root)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('un lot survit au redémarrage, même coupé en pleine ligne', () async {
    final journal = TagEditJournal(root: root);
    final id = journal.newBatchId(TagEditKind.titles);
    await journal.add(id, _title(1, '/a.mp3', 'Été (Official)', 'Été'));
    File('${root.path}/tag_edits/$id.jsonl').writeAsStringSync(
      '{"id":2,"path":"/b.m',
      mode: FileMode.append,
    );
    final batch = (await TagEditJournal(root: root).list()).single;
    expect(batch.kind, TagEditKind.titles);
    expect(batch.edits.single.oldTitle, 'Été (Official)');
  });

  test('retirer le dernier morceau supprime le lot ; 50 lots au plus',
      () async {
    final journal = TagEditJournal(root: root);
    for (var i = 0; i < 53; i++) {
      await journal.add('${1000 + i}_titles', _title(1, '/a', 'x', 'y'));
    }
    final batches = await journal.list();
    expect(batches, hasLength(TagEditJournal.maxBatches));
    expect(batches.first.id, '1052_titles');
    await journal.remove('1052_titles', {'/a'});
    expect((await journal.list()).first.id, '1051_titles');
  });

  test('un lot relu au même moment disparaît quand même', () async {
    final journal = TagEditJournal(root: root);
    await journal.add('1_titles', _title(1, '/a', 'x', 'y'));
    final reader = await File('${root.path}/tag_edits/1_titles.jsonl').open();
    Timer(const Duration(milliseconds: 60), () => unawaited(reader.close()));

    await journal.remove('1_titles', {'/a'});

    expect(await journal.list(), isEmpty);
  });

  test('titres : rétabli, modifié depuis, introuvable, déplacé', () async {
    final tags = {'/a': 'Net', '/b': 'Corrigé à la main', '/new': 'Net'};
    final c = container([_song(1, '/a'), _song(2, '/b'), _song(4, '/new')]);
    final journal = c.read(tagEditJournalProvider);
    for (final (id, path) in [(1, '/a'), (2, '/b'), (3, '/c'), (4, '/old')]) {
      await journal.add('1_titles', _title(id, path, 'Brut', 'Net'));
    }
    final summary = await c.read(tagEditUndoProvider).run(
      (await journal.batch('1_titles'))!,
      titleReader: (s) async => (title: tags[s.filePath], artist: 'A'),
      titleWriter: (s, {title, artist}) async {
        expect(artist, isNull);
        tags[s.filePath] = title!;
        return null;
      },
    );
    expect(tags, {'/a': 'Brut', '/b': 'Corrigé à la main', '/new': 'Brut'});
    expect(
      summary.message,
      '2 morceaux rétablis — 1 modifié depuis, laissé tel quel — '
      '1 introuvable',
    );
    // Ce qui n'a pas été rétabli reste dans l'historique.
    final rest = (await journal.batch('1_titles'))!.edits;
    expect(rest.map((e) => e.filePath), ['/b', '/c']);
  });

  test('un échec d’écriture reste annulable', () async {
    final c = container([_song(1, '/a')]);
    final journal = c.read(tagEditJournalProvider);
    await journal.add('1_titles', _title(1, '/a', 'Brut', 'Net'));
    final summary = await c.read(tagEditUndoProvider).run(
      (await journal.batch('1_titles'))!,
      titleReader: (s) async => (title: 'Net', artist: null),
      titleWriter: (s, {title, artist}) async => 'refusé',
    );
    expect(summary.failed, 1);
    expect(await journal.batch('1_titles'), isNotNull);
  });

  test('pochette : la nôtre est retirée d’un vrai MP3, une autre reste',
      () async {
    final file = File('${root.path}/s.mp3')
      ..writeAsBytesSync([
        // Une trame MP3 (128 kbit/s, 44,1 kHz) répétée.
        for (var i = 0; i < 20; i++) ...[
          0xFF, 0xFB, 0x90, 0x00,
          ...List.filled(413, 0),
        ],
      ]);
    Uint8List jpeg(int fill) =>
        Uint8List.fromList([0xFF, 0xD8, 0xFF, ...List.filled(500, fill)]);
    Future<String?> write(Song s, Uint8List art) async {
      const none = emptyTrackMetadata;
      await Id3Writer.writeMetadata(s.filePath, (
        title: none.title,
        artist: none.artist,
        album: none.album,
        albumArtist: none.albumArtist,
        genre: none.genre,
        year: none.year,
        trackNumber: none.trackNumber,
        trackTotal: none.trackTotal,
        discNumber: none.discNumber,
        discTotal: none.discTotal,
        composer: none.composer,
        comment: none.comment,
        artwork: art,
      ));
      return null;
    }

    final song = _song(1, file.path);
    final c = container([song]);
    final journal = c.read(tagEditJournalProvider);
    final undo = c.read(tagEditUndoProvider);
    await journal.add(
      '1_covers',
      TagEdit(
        songId: 1,
        filePath: file.path,
        cover: coverFingerprint(jpeg(1)),
      ),
    );
    Future<Uint8List?> art() async =>
        (await Id3Reader.readFullMetadata(file.path)).artwork;

    await write(song, jpeg(2)); // une autre pochette, mise depuis
    final batch = (await journal.batch('1_covers'))!;
    expect((await undo.run(batch, coverWriter: write)).changed, 1);
    expect(await art(), isNotNull);

    await write(song, jpeg(1));
    expect((await undo.run(batch, coverWriter: write)).restored, 1);
    expect(await art(), isNull);
    expect(await journal.list(), isEmpty);
  });

  testWidgets('Historique montre le lot', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          tagBackupsProvider.overrideWith((ref) async => []),
          tagEditBatchesProvider.overrideWith(
            (ref) async => [
              TagEditBatch(
                id: '1_titles',
                kind: TagEditKind.titles,
                date: DateTime(2026, 12, 21, 20, 5),
                edits: [
                  _title(1, '/a', 'x', 'y'),
                  _title(2, '/b', 'x', 'y'),
                ],
              ),
            ],
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: BackupTab())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Titres et artistes : 2 morceaux'), findsOneWidget);
    expect(find.text('21/12 20:05'), findsOneWidget);
    await tester.tap(find.byTooltip('Rétablir tout le lot'));
    await tester.pumpAndSettle();
    expect(find.text('Rétablir les anciens titres ?'), findsOneWidget);
  });
}
