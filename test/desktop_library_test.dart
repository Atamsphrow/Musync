// La version PC : dossiers de musique, tags lus dans les fichiers, et
// remplacement d'un fichier que le lecteur tient ouvert.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/audio/mp3_gapless.dart';
import 'package:musync/core/audio/vorbis_tags.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/swap_file.dart';
import 'package:musync/features/library/data/desktop/desktop_audio_query.dart';
import 'package:musync/features/library/data/desktop/music_folders_store.dart';
import 'package:musync/features/library/data/excluded_dirs_store.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:on_audio_query_platform_interface/on_audio_query_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

List<int> _le32(int n) => [n & 255, n >> 8 & 255, n >> 16 & 255, n >> 24 & 255];
List<int> _be32(int n) => _le32(n).reversed.toList();
List<int> _be24(int n) => _be32(n).sublist(1);

List<int> _comments(Map<String, String> tags) => [
  ..._le32(4), ...'test'.codeUnits, //
  ..._le32(tags.length),
  for (final MapEntry(:key, :value) in tags.entries)
    ...() {
      final text = utf8.encode('$key=$value');
      return [..._le32(text.length), ...text];
    }(),
];

List<int> _pictureBlock(List<int> image) => [
  ..._be32(3), //
  ..._be32(9), ...'image/png'.codeUnits,
  ..._be32(0),
  ...List.filled(16, 0),
  ..._be32(image.length), ...image,
];

/// A FLAC of [seconds] at 44.1 kHz: its headers, without any sound.
List<int> _flac({
  required int seconds,
  Map<String, String> tags = const {},
  List<int>? picture,
}) {
  final samples = 44100 * seconds;
  final info = [
    ...List.filled(10, 0),
    44100 >> 12, 44100 >> 4 & 255, (44100 & 15) << 4, 0, //
    ..._be32(samples),
    ...List.filled(16, 0),
  ];
  final comments = _comments(tags);
  final cover = picture == null ? null : _pictureBlock(picture);
  return [
    ...'fLaC'.codeUnits,
    0, ..._be24(info.length), ...info, //
    if (cover != null) ...[6, ..._be24(cover.length), ...cover],
    0x84, ..._be24(comments.length), ...comments,
  ];
}

/// Ogg pages holding one packet each, the last stamped with [granule].
List<int> _ogg(List<List<int>> packets, int granule) => [
  for (final (i, packet) in packets.indexed)
    ...() {
      final lacing = [
        ...List.filled(packet.length ~/ 255, 255),
        packet.length % 255,
      ];
      final last = i == packets.length - 1;
      return [
        ...'OggS'.codeUnits, 0, 0, //
        ..._le32(last ? granule : 0), ..._le32(0),
        ...List.filled(12, 0),
        lacing.length, ...lacing,
        ...packet,
      ];
    }(),
];

void main() {
  late Directory dir;
  late Directory music;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('musync_pc_');
    music = await Directory(p.join(dir.path, 'Musique')).create();
  });
  tearDown(() => dir.delete(recursive: true));

  Future<File> write(String name, List<int> bytes) async {
    final file = File(p.join(music.path, name));
    await file.parent.create(recursive: true);
    return file.writeAsBytes(bytes);
  }

  DesktopAudioQuery query() => DesktopAudioQuery(
    folders: MusicFoldersStore(defaultFolder: () => music.path),
    cacheRoot: dir,
  );

  group('bibliothèque', () {
    test('trouve les morceaux des sous-dossiers, avec leurs tags', () async {
      await write(
        p.join('Été', 'a.flac'),
        _flac(
          seconds: 90,
          tags: {'title': 'Été', 'Artist': 'Zoé', 'ALBUM': 'Soleil'},
        ),
      );
      await write('Sans tag.FLAC', _flac(seconds: 30));
      await write('photo.jpg', [1, 2, 3]);
      await write(p.join('.corbeille', 'b.flac'), _flac(seconds: 30));

      final songs = await query().querySongs();

      expect(songs.map((s) => s.displayNameWOExt), {'a', 'Sans tag'});
      final song = songs.firstWhere((s) => s.displayNameWOExt == 'a');
      expect(song.title, 'Été');
      expect(song.artist, 'Zoé');
      expect(song.album, 'Soleil');
      expect(song.duration, 90000);
      expect(File(song.data).existsSync(), isTrue);
    });

    test('un fichier abîmé reste listé, sans arrêter le scan', () async {
      await write('abime.flac', [...'fLaC'.codeUnits, 4, 0, 0, 9, 255]);
      await write('abime.mp3', [1, 2, 3]);
      await write('abime.m4a', [1, 2, 3]);
      await write('bon.flac', _flac(seconds: 30, tags: {'TITLE': 'Bon'}));

      final songs = await query().querySongs();

      expect(songs, hasLength(4));
      expect(songs.map((s) => s.title), contains('Bon'));
    });

    test('ne relit que les fichiers changés, même après redémarrage', () async {
      final file = await write(
        'a.flac',
        _flac(seconds: 30, tags: {'TITLE': 'Un'}),
      );
      await write('b.flac', _flac(seconds: 30, tags: {'TITLE': 'Deux'}));
      await query().querySongs();

      await file.writeAsBytes(_flac(seconds: 30, tags: {'TITLE': 'Changé'}));
      DebugLog.instance.clear();
      final songs = await query().querySongs();

      expect(songs.map((s) => s.title), {'Changé', 'Deux'});
      expect(DebugLog.instance.report(), contains('2 morceaux, 1 analysés'));
    });

    test('garde le même id d’un scan à l’autre et donne la pochette', () async {
      final file = await write(
        'a.flac',
        _flac(seconds: 30, picture: [7, 8, 9]),
      );
      final first = await query().querySongs();
      final second = query();
      final again = await second.querySongs();

      expect(again.single.id, first.single.id);
      expect(
        await second.queryArtwork(again.single.id, ArtworkType.AUDIO),
        [7, 8, 9],
      );
      expect(await second.queryArtwork(12345, ArtworkType.AUDIO), isNull);
      expect(file.existsSync(), isTrue);
    });

    test('un dossier absent n’empêche pas les autres', () async {
      await write('a.flac', _flac(seconds: 30));
      const store = MusicFoldersStore();
      await store.save([p.join(dir.path, 'debranche'), music.path]);

      final songs = await DesktopAudioQuery(cacheRoot: dir).querySongs();

      expect(songs, hasLength(1));
    });
  });

  group('dossiers choisis', () {
    test('un dossier déjà couvert ne s’ajoute pas, un parent remplace', () {
      final a = p.join(dir.path, 'a');
      final b = p.join(dir.path, 'a', 'b');
      expect(MusicFoldersStore.withFolder([a], b), [a]);
      expect(MusicFoldersStore.withFolder([a], a), [a]);
      expect(MusicFoldersStore.withFolder([b], a), [a]);
      final other = p.join(dir.path, 'ab');
      expect(MusicFoldersStore.withFolder([a], other), [a, other]);
    });

    test('tout retirer est un choix, pas un retour au dossier par défaut',
        () async {
      final store = MusicFoldersStore(defaultFolder: () => music.path);
      expect(await store.load(), [music.path]);
      await store.save(const []);
      expect(await store.load(), isEmpty);
    });
  });

  group('tags Ogg', () {
    test('Opus : tags, durée et pochette', () async {
      final file = await write(
        'a.opus',
        _ogg([
          [...'OpusHead'.codeUnits, 1, 2, 312 & 255, 312 >> 8, 0, 0, 0, 0],
          [
            ...'OpusTags'.codeUnits,
            ..._comments({
              'TITLE': 'Une chanson',
              'METADATA_BLOCK_PICTURE': base64.encode(
                _pictureBlock(List.filled(600, 5)),
              ),
            }),
          ],
          [0],
        ], 48000 * 20 + 312),
      );

      final info = await VorbisTagReader.read(file.path, withPicture: true);

      expect(info.title, 'Une chanson');
      expect(info.duration, const Duration(seconds: 20));
      expect(info.picture, List.filled(600, 5));
    });

    test('Vorbis : durée selon sa fréquence', () async {
      final file = await write(
        'a.ogg',
        _ogg([
          [1, ...'vorbis'.codeUnits, 0, 0, 0, 0, 2, ..._le32(22050), 0],
          [3, ...'vorbis'.codeUnits, ..._comments({'ARTIST': 'Dan'})],
          [0],
        ], 22050 * 7),
      );

      final info = await VorbisTagReader.read(file.path);

      expect(info.artist, 'Dan');
      expect(info.duration, const Duration(seconds: 7));
    });
  });

  test('durée d’un MP3 sans en-tête Xing, d’après son débit', () async {
    // MPEG-1 layer III, 128 kbit/s, 44.1 kHz: 417 bytes a frame.
    final frame = [0xFF, 0xFB, 0x90, 0x00, ...List.filled(413, 0)];
    final file = await write('a.mp3', [
      for (var i = 0; i < 1000; i++) ...frame,
    ]);
    final duration = await Mp3GaplessReader.readDuration(file.path);
    expect(duration!.inMilliseconds, closeTo(417 * 1000 * 8 / 128, 1));
  });

  group('remplacer un fichier', () {
    test('ouvert en lecture : la mise de côté prend le relais', () async {
      final target = await write('a.mp3', [1]);
      final ready = await write('a.tmp', [2]);
      var first = true;

      await swapInto(
        ready,
        target.path,
        setAside: true,
        rename: (from, to) async {
          if (first) {
            first = false;
            throw const FileSystemException('fichier ouvert');
          }
          await from.rename(to);
        },
      );

      expect(target.readAsBytesSync(), [2]);
      expect(music.listSync(), hasLength(1));
    });

    test('si le nouveau ne passe pas, l’ancien revient', () async {
      final target = await write('a.mp3', [1]);
      final ready = await write('a.tmp', [2]);

      await expectLater(
        swapInto(
          ready,
          target.path,
          setAside: true,
          rename: (from, to) async {
            if (from.path == ready.path) {
              throw const FileSystemException('refusé');
            }
            await from.rename(to);
          },
        ),
        throwsA(isA<FileSystemException>()),
      );

      expect(target.readAsBytesSync(), [1]);
    });

    test('pour de vrai', () async {
      final target = await write('a.mp3', [1]);
      final ready = await write('a.tmp', [2]);
      await swapInto(ready, target.path);
      expect(target.readAsBytesSync(), [2]);
    });

    test('lu au même moment : la fin de la lecture est attendue', () async {
      final target = await write('a.mp3', [1]);
      final reader = await target.open();
      Timer(const Duration(milliseconds: 60), () => unawaited(reader.close()));

      await swapInto(await write('a.tmp', [2]), target.path);

      expect(target.readAsBytesSync(), [2]);
      expect(music.listSync(), hasLength(1));
    });

    test('occupé : réessayé ; une autre erreur : dite aussitôt', () async {
      var tries = 0;
      Future<void> refuse({required int code, required int times}) async {
        if (tries++ < times) {
          throw FileSystemException('refusé', 'a.mp3', OSError('', code));
        }
      }

      await patiently(() => refuse(code: 32, times: 3), onWindows: true);
      expect(tries, 4);

      tries = 0;
      await expectLater(
        patiently(() => refuse(code: 2, times: 3), onWindows: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(tries, 1);
    });
  });

  test('un .lrc posé à côté d’un morceau compte aussitôt', () async {
    debugIsDesktopOverride = true;
    addTearDown(() => debugIsDesktopOverride = null);
    final song = await write('a.flac', _flac(seconds: 30));
    final lyrics = File(p.setExtension(song.path, '.lrc'));
    final scanner = LyricsStatusScanner();
    expect(await scanner.statusOf(song.path), LyricsStatus.none);

    await lyrics.writeAsString('[00:01.00]Une ligne');
    expect(await scanner.statusOf(song.path), LyricsStatus.synced);

    await lyrics.delete();
    expect(await scanner.statusOf(song.path), LyricsStatus.none);
  });

  test('un dossier exclu couvre ses fichiers', () {
    final excluded = [ExcludedDirsStore.normalise(p.join(music.path, 'x'))];
    expect(
      ExcludedDirsStore.isExcluded(p.join(music.path, 'x', 'a.mp3'), excluded),
      isTrue,
    );
    expect(
      ExcludedDirsStore.isExcluded(p.join(music.path, 'xy', 'a.mp3'), excluded),
      isFalse,
    );
  });

  test('le Journal copié ne montre pas les dossiers Windows', () {
    DebugLog.instance
      ..clear()
      ..warning('Tags', r"Illisible : C:\Users\Jean Dupont\Music\a b.mp3");
    final report = DebugLog.instance.report();
    expect(report, isNot(contains('Dupont')));
    expect(report, contains('a b.mp3'));
  });

  test('la pochette lue est une copie exacte', () async {
    final image = Uint8List.fromList(List.generate(300, (i) => i % 256));
    final file = await write('a.flac', _flac(seconds: 1, picture: image));
    final info = await VorbisTagReader.read(file.path, withPicture: true);
    expect(info.picture, image);
    expect((await VorbisTagReader.read(file.path)).picture, isNull);
  });
}
