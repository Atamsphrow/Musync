// Pochette intégrée lue dans le fichier : « sans pochette » seulement quand
// le fichier le dit vraiment.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/player/data/artwork_cache.dart';

List<int> _frame(String id, List<int> body) => [
  ...id.codeUnits,
  0, 0, (body.length >> 8) & 0xFF, body.length & 0xFF, // v2.3 : big-endian
  0, 0,
  ...body,
];

List<int> _tag(List<List<int>> frames, {int padding = 16}) {
  final body = [for (final f in frames) ...f, ...List.filled(padding, 0)];
  final n = body.length;
  return [
    0x49, 0x44, 0x33, 3, 0, 0,
    (n >> 21) & 0x7F, (n >> 14) & 0x7F, (n >> 7) & 0x7F, n & 0x7F,
    ...body,
    0xFF, 0xFB, 0, 0, // début d'une trame MPEG
  ];
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musync_apic'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<bool?> stateOf(String name, List<int> bytes) {
    final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    return ArtworkCache.embeddedPictureState(file.path);
  }

  test('pas de tag ID3 : pas de pochette', () async {
    expect(
      await stateOf('a.mp3', [0xFF, 0xFB, 0, 0, ...List.filled(32, 0)]),
      isFalse,
    );
  });

  test('tag sans APIC : pas de pochette', () async {
    expect(
      await stateOf('b.mp3', _tag([_frame('TIT2', [0, ...'Titre'.codeUnits])])),
      isFalse,
    );
  });

  test('tag avec APIC : pochette', () async {
    expect(
      await stateOf(
        'c.mp3',
        _tag([
          _frame('TIT2', [0, ...'Titre'.codeUnits]),
          _frame('APIC', [0, ...'image/jpeg'.codeUnits, 0, 3, 0, 0xFF, 0xD8]),
        ]),
      ),
      isTrue,
    );
  });

  test('autre conteneur : on ne sait pas', () async {
    expect(await stateOf('d.m4a', [0, 0, 0, 0]), isNull);
  });
}
