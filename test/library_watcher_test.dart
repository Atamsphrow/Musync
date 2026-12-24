// La bibliothèque du PC suit ses dossiers : un vrai changement la relit, les
// écritures de Musync lui-même non.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/desktop/desktop_audio_query.dart';
import 'package:musync/features/library/data/desktop/library_watcher.dart';
import 'package:musync/features/library/data/desktop/music_folders_store.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory folder;
  late StreamController<FileSystemEvent> disk;
  late List<String> known;
  late int changes;
  LibraryWatcher? watcher;

  const calm = Duration(milliseconds: 30);
  Future<void> settle() => Future<void>.delayed(calm * 10);

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('musync_veille_');
    disk = StreamController<FileSystemEvent>.broadcast();
    known = [];
    changes = 0;
  });
  tearDown(() async {
    watcher?.dispose();
    await disk.close();
    if (await folder.exists()) await folder.delete(recursive: true);
  });

  void start({List<String>? folders, Duration retry = calm}) =>
      watcher = LibraryWatcher(
        folders: folders ?? [folder.path],
        knownPaths: () => known,
        onChange: () => changes++,
        calm: calm,
        retry: retry,
        watch: (_) => disk.stream,
      );

  Future<String> write(String name) async {
    final file = File(p.join(folder.path, name));
    await file.create(recursive: true);
    return file.path;
  }

  test(
    'un album copié : une seule relecture, une fois le calme revenu',
    () async {
      start();
      // Written first: a slow disk must not pass for a calm one.
      final album = [for (var i = 0; i < 12; i++) await write('$i.mp3')];
      for (final path in album) {
        disk.add(FileSystemCreateEvent(path, false));
      }
      expect(changes, 0);
      await settle();
      expect(changes, 1);
    },
  );

  test('un morceau supprimé, seul ou avec son dossier', () async {
    known = [p.join(folder.path, 'Album', 'a.mp3')];
    start();
    disk.add(FileSystemDeleteEvent(p.join(folder.path, 'Album'), true));
    await settle();
    expect(changes, 1);
    disk.add(FileSystemDeleteEvent(known.single, false));
    await settle();
    expect(changes, 2);
  });

  test('un dossier déplacé d’un bloc est ouvert pour voir', () async {
    start();
    await write('Pleins/a.flac');
    await write('Photos/b.jpg');
    disk.add(FileSystemCreateEvent(p.join(folder.path, 'Photos'), true));
    await settle();
    expect(changes, 0);
    disk.add(FileSystemCreateEvent(p.join(folder.path, 'Pleins'), true));
    await settle();
    expect(changes, 1);
  });

  test('Musync qui écrit dans un morceau connu ne relance rien', () async {
    final song = await write('a.mp3');
    known = [song];
    start();
    disk
      ..add(FileSystemCreateEvent('$song.tmp', false))
      ..add(FileSystemMoveEvent('$song.tmp', false, song))
      ..add(FileSystemModifyEvent(folder.path, true, true));
    await settle();
    expect(changes, 0);
  });

  test('un morceau réécrit par un autre logiciel est relu', () async {
    final song = await write('a.mp3');
    known = [song];
    start();
    disk.add(FileSystemModifyEvent(song, false, true));
    await settle();
    expect(changes, 1);
  });

  test('des paroles .lrc posées, retouchées ou retirées sont vues', () async {
    known = [await write('a.mp3')];
    start();
    final lyrics = await write('a.lrc');
    for (final (i, event) in [
      FileSystemCreateEvent(lyrics, false),
      FileSystemModifyEvent(lyrics, false, true),
      FileSystemDeleteEvent(lyrics, false),
    ].indexed) {
      disk.add(event);
      await settle();
      expect(changes, i + 1);
    }
  });

  test('un disque rebranché est surveillé et relu', () async {
    final usb = p.join(folder.path, 'usb');
    start(folders: [usb]);
    await settle();
    expect(changes, 0);
    await Directory(usb).create();
    await settle();
    expect(changes, 1);
    disk.add(FileSystemCreateEvent(await write('usb/a.mp3'), false));
    await settle();
    expect(changes, 2);
  });

  test('la surveillance perdue reprend', () async {
    start();
    disk.addError(const FileSystemException('tampon plein'));
    await settle();
    expect(changes, 1, reason: 'ce qui s’est passé entre-temps est relu');
  });

  test('un vrai fichier créé est vu', () async {
    watcher = LibraryWatcher(
      folders: [folder.path],
      knownPaths: () => known,
      onChange: () => changes++,
      calm: calm,
    );
    await write('vrai.mp3');
    for (var i = 0; i < 40 && changes == 0; i++) {
      await settle();
    }
    // Windows announces it twice: created, then written.
    expect(changes, greaterThan(0));
  });

  test('fichiers ouverts : dossiers déroulés, le reste écarté', () async {
    final query = DesktopAudioQuery(
      folders: MusicFoldersStore(defaultFolder: () => null),
      cacheRoot: folder,
    );
    final one = await write('seul.mp3');
    await write('Album/2.mp3');
    await write('Album/1.mp3');
    await write('Album/pochette.jpg');
    final songs = (await query.describe([
      one,
      p.join(folder.path, 'Album'),
      p.join(folder.path, 'absent.mp3'),
      p.join(folder.path, 'Album', 'pochette.jpg'),
    ])).map(MusicScanner.songFrom).toList();
    expect([for (final s in songs) s.title], ['seul', '1', '2']);
    expect(songs.first.artist, MusicScanner.unknownArtist);
    expect(songs.first.id, MusicScanner.stableIdForPath(one));
  });
}
