// Pochettes en ligne : le bon morceau seulement, une vraie image, et une
// panne d'un catalogue ne condamne pas l'autre.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musync/features/library/data/cover_art_search.dart';

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, Object?> _deezer(String title, String artist, String cover) => {
  'title': title,
  'duration': 263,
  'artist': {'name': artist},
  'album': {'title': '÷', 'cover_xl': cover},
};

void main() {
  test('Deezer : le morceau correspondant, image téléchargée', () async {
    final asked = <Uri>[];
    final search = CoverArtSearch(
      MockClient((request) async {
        asked.add(request.url);
        if (request.url.host == 'api.deezer.com') {
          return _json({
            'data': [
              _deezer('Shape of You', 'Ed Sheeran', 'https://img/x.jpg'),
              _deezer('Perfect', 'Ed Sheeran', 'https://img/perfect.jpg'),
            ],
          });
        }
        if (request.url.host == 'itunes.apple.com') return _json({});
        if (request.url.path == '/perfect.jpg') {
          return http.Response.bytes(_jpeg, 200);
        }
        return http.Response('', 404);
      }),
    );
    final found = await search.find(
      title: 'Perfect',
      artist: 'Ed Sheeran',
      durationMs: 263000,
    );
    expect(found, isNotNull);
    expect(found!.candidate.source, 'Deezer');
    expect(found.bytes, _jpeg);
    expect(asked.map((u) => u.path), isNot(contains('/x.jpg')));
  });

  test('iTunes en secours, en 600 px', () async {
    final search = CoverArtSearch(
      MockClient((request) async {
        if (request.url.host == 'api.deezer.com') {
          return http.Response('panne', 500);
        }
        if (request.url.host == 'itunes.apple.com') {
          return _json({
            'results': [
              {
                'trackName': 'Perfect',
                'artistName': 'Ed Sheeran',
                'artworkUrl100': 'https://is1.mzstatic.com/a/100x100bb.jpg',
              },
            ],
          });
        }
        expect(request.url.path, '/a/600x600bb.jpg');
        return http.Response.bytes(_jpeg, 200);
      }),
    );
    final found = await search.find(title: 'Perfect', artist: 'Ed Sheeran');
    expect(found?.candidate.source, 'iTunes');
  });

  test('autre morceau, ou pas une image : rien', () async {
    final search = CoverArtSearch(
      MockClient((request) async {
        if (request.url.host == 'api.deezer.com') {
          return _json({
            'data': [
              _deezer('Perfect', 'Ed Sheeran', 'https://img/html.jpg'),
              _deezer('Autre chose', 'Quelqu’un', 'https://img/ok.jpg'),
            ],
          });
        }
        if (request.url.host == 'itunes.apple.com') return _json({});
        if (request.url.path == '/html.jpg') {
          return http.Response('<html>', 200);
        }
        return http.Response.bytes(_jpeg, 200);
      }),
    );
    expect(await search.find(title: 'Perfect', artist: 'Ed Sheeran'), isNull);
  });

  test('sans artiste : pas de recherche', () async {
    var calls = 0;
    final search = CoverArtSearch(
      MockClient((_) async {
        calls++;
        return http.Response('', 404);
      }),
    );
    expect(await search.find(title: 'Perfect', artist: ''), isNull);
    expect(calls, 0);
  });
}
