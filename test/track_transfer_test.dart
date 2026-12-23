// Du téléphone au PC et retour : chaque morceau de l'export est retrouvé
// dans la bibliothèque d'arrivée, jamais deviné.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/library/data/favorites_store.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/settings/data/settings_export.dart';
import 'package:musync/features/settings/data/settings_import.dart';
import 'package:musync/features/settings/data/track_transfer.dart';
import 'package:shared_preferences/shared_preferences.dart';

Song _song(
  String path, {
  String title = 'Titre',
  String artist = 'Artiste',
  int duration = 180000,
}) => Song(
  id: path.hashCode,
  title: title,
  artist: artist,
  album: '',
  duration: duration,
  filePath: path,
);

FavoriteKey _track({
  String title = 'Titre',
  String artist = 'Artiste',
  int duration = 180000,
}) => FavoriteKey(id: -1, title: title, artist: artist, durationMs: duration);

void main() {
  const phone = '/storage/emulated/0/Music/Dassin/Été indien.mp3';

  Map<String, String> match(FavoriteKey? track, List<Song> songs) =>
      matchTracks(paths: [phone], described: {phone: ?track}, songs: songs);

  group('matchTracks', () {
    test('un chemin déjà connu reste le même', () {
      expect(match(_track(), [_song(phone)]), {phone: phone});
    });

    test('même nom de fichier et même durée, sur un chemin Windows', () {
      const pc = r'D:\Musique\été indien.MP3';
      expect(match(_track(), [_song(pc, duration: 181500)]), {phone: pc});
    });

    test('même nom mais autre durée : un autre morceau', () {
      expect(
        match(_track(), [_song(r'D:\Été indien.mp3', duration: 90000)]),
        isEmpty,
      );
    });

    test('sans durée connue, le dossier doit confirmer', () {
      expect(match(null, [_song(r'D:\Divers\Été indien.mp3')]), isEmpty);
      const pc = r'D:\Musique\Dassin\Été indien.mp3';
      expect(match(null, [_song(pc)]), {phone: pc});
    });

    test('deux copies : celle du même dossier, sinon aucune', () {
      const good = r'D:\Dassin\Été indien.mp3';
      expect(match(_track(), [_song(r'D:\Vrac\Été indien.mp3'), _song(good)]), {
        phone: good,
      });
      expect(
        match(_track(), [
          _song(r'D:\A\Été indien.mp3'),
          _song(r'D:\B\Été indien.mp3'),
        ]),
        isEmpty,
      );
    });

    test('fichier renommé : retrouvé par titre, artiste et durée', () {
      const pc = r'D:\01 - ete.mp3';
      expect(match(_track(), [_song(pc, title: ' titre')]), {phone: pc});
      expect(match(_track(), [_song(pc, artist: 'Autre')]), isEmpty);
    });

    test('deux morceaux de l’export ne deviennent jamais le même', () {
      const other = '/storage/1234/Été indien.mp3';
      final found = matchTracks(
        paths: [phone, other],
        described: {phone: _track(), other: _track()},
        songs: [_song(r'D:\Été indien.mp3')],
      );
      expect(found, hasLength(1));
    });
  });

  group('téléphone → PC', () {
    late Directory root;
    late Directory phoneDir;
    late Directory pcDir;
    const pc = r'C:\Users\moi\Music\Été indien.mp3';
    const absent = '/storage/emulated/0/Music/Absent.mp3';

    setUp(() async {
      root = await Directory.systemTemp.createTemp('musync_transfert_');
      phoneDir = await Directory('${root.path}/phone').create();
      pcDir = await Directory('${root.path}/pc').create();
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(() => root.delete(recursive: true));

    Map<String, Object> words(String text) => {
      'hash': text,
      'lines': {
        '0': [
          {'offsetMs': 0, 'durationMs': 100, 'text': text},
        ],
      },
    };

    Future<ImportBundle> transfer({String from = 'android'}) async {
      await File('${phoneDir.path}/listening_history.json').writeAsString(
        jsonEncode({
          phone: {'count': 7, 'last': 1000},
        }),
      );
      await File(
        '${phoneDir.path}/lyrics_word_timings.json',
      ).writeAsString(jsonEncode({phone: words('téléphone')}));
      await File(
        '${pcDir.path}/lyrics_word_timings.json',
      ).writeAsString(jsonEncode({r'C:\autre.mp3': words('pc')}));
      final built =
          await SettingsExporter(
            supportDir: phoneDir,
            documentsDir: phoneDir,
          ).build(
            preferences: {
              FavoritesStore.prefsKey: [phone, absent],
              'last_song_path': absent,
              'last_song_position_ms': 42,
            },
            library: [
              _song(phone),
              _song(absent, title: 'Absent'),
              _song('/storage/emulated/0/Music/Pas cité.mp3'),
            ],
          );
      expect((built['tracks']! as Map).keys, unorderedEquals([phone, absent]));
      final file = File('${root.path}/export.json');
      await file.writeAsString(jsonEncode({...built, 'platform': from}));
      final importer = SettingsImporter(supportDir: pcDir, documentsDir: pcDir);
      return importer.adapt(
        await importer.parse(file),
        library: [_song(pc)],
        platform: 'windows',
      );
    }

    test(
      'favoris, écoutes et mot à mot arrivent sur les fichiers du PC',
      () async {
        final bundle = await transfer();

        expect(bundle.tracksNamed, 2);
        expect(bundle.tracksFound, 1);
        expect(bundle.preferences[FavoritesStore.prefsKey], [pc, absent]);
        expect((bundle.files[kListeningHistoryFile]! as Map).keys, [pc]);
        expect(
          (bundle.files[kWordTimingsFile]! as Map).keys,
          unorderedEquals([pc, r'C:\autre.mp3']),
          reason: 'le mot à mot déjà sur le PC est gardé',
        );
        expect(bundle.tagBackups, isNull);
        expect(bundle.preferences, isNot(contains('last_song_path')));
        expect(bundle.preferences, isNot(contains('last_song_position_ms')));
      },
    );

    test('un favori dont le fichier est copié plus tard est reconnu', () async {
      final bundle = await transfer();
      final prefs = await SharedPreferences.getInstance();
      await SettingsImporter(
        supportDir: pcDir,
        documentsDir: pcDir,
      ).apply(bundle, prefs);

      final store = FavoritesStore(prefsOverride: prefs);
      final later = _song(r'C:\Users\moi\Music\Absent.mp3', title: 'Absent');
      final result = reconcileFavorites(
        favorites: await store.load(),
        keys: await store.loadKeys(),
        songs: [_song(pc), later],
        fileExists: (_) => false,
      );
      expect(result.favorites, [pc, later.filePath]);
    });

    test('même type d’appareil : tout est remplacé, comme avant', () async {
      final bundle = await transfer(from: 'windows');
      expect(bundle.tagBackups, isNotNull);
      expect((bundle.files[kWordTimingsFile]! as Map).keys, [pc]);
      expect(bundle.preferences['last_song_path'], absent);
    });
  });
}
