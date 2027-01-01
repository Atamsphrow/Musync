// Naming the container before writing to it.
//
// This covers T31, the file-destroying bug: an M4A was read as "an MP3 with no
// tag yet", so the writer prepended an ID3v2 tag to an MP4 container and
// invalidated every atom offset in it. The fixtures here are synthesised
// headers, deliberately — the point of the ticket is to stop reproducing this
// against the user's own collection.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/audio_container.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/id3_writer.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/id3/tag_metadata.dart';

/// The bytes an MP4 opens with: a size field, then `ftyp`, then a brand.
Uint8List _m4aHeader() => Uint8List.fromList([
  0x00, 0x00, 0x00, 0x18, // atom size : 24 octets (4 taille + 4 `ftyp` +
  // 4 marque + 4 version + 8 compat) — pas 0x20 : la taille annoncée
  // doit être la taille réelle de l'atome.
  ...ascii.encode('ftyp'),
  ...ascii.encode('M4A '),
  0x00, 0x00, 0x02, 0x00,
  ...ascii.encode('isomiso2'),
  // Stand-in for the rest of the container.
  ...List<int>.generate(4096, (i) => (i * 13) % 256),
]);

/// A minimal but structurally valid M4A: ftyp + moov + mdat.
/// The M4A writer needs a real moov to work with.
Uint8List _validM4a() {
  Uint8List atom(String type, Uint8List payload) {
    final size = 8 + payload.length;
    return Uint8List.fromList([
      (size >> 24) & 0xFF,
      (size >> 16) & 0xFF,
      (size >> 8) & 0xFF,
      size & 0xFF,
      ...ascii.encode(type),
      ...payload,
    ]);
  }

  final ftyp = atom('ftyp', Uint8List.fromList([
    ...ascii.encode('M4A '),
    0, 0, 0, 0,
    ...ascii.encode('isom'),
  ]));
  // Un moov vide n'est pas réaliste : le writer M4A le reconstruit, mais
  // un vrai moov contient au moins un `mvhd` (timescale + durée, offsets
  // 12 et 16 du payload, version 0). Le fixture s'en approche.
  final mvhdPayload = Uint8List(100);
  final mvhdView = ByteData.sublistView(mvhdPayload);
  mvhdView.setUint32(12, 1000); // timescale
  mvhdView.setUint32(16, 1000); // duration (1 s)
  final moov = atom('moov', atom('mvhd', mvhdPayload));
  final mdat = atom('mdat', Uint8List.fromList(
    List<int>.generate(256, (i) => i % 256),
  ));
  return Uint8List.fromList([...ftyp, ...moov, ...mdat]);
}

Uint8List _mp3WithTag() => Uint8List.fromList([
  ...ascii.encode('ID3'),
  4, 0, 0,
  0, 0, 0, 0, // empty tag body
  ...List<int>.generate(2048, (i) => (i * 7) % 256),
]);

/// The bytes a WMA opens with: the identifier of an ASF header, then its size.
Uint8List _wmaHeader() => Uint8List.fromList([
  0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, //
  0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C,
  ...List<int>.generate(512, (i) => i % 256),
]);

/// An MP3 with no tag at all: straight into an MPEG frame sync.
Uint8List _mp3Bare() => Uint8List.fromList([
  0xFF,
  0xFB,
  0x90,
  0x00,
  ...List<int>.generate(2048, (i) => (i * 11) % 256),
]);

void main() {
  group('detect', () {
    test('an ID3 tag means MP3', () {
      expect(AudioContainerReader.detect(_mp3WithTag()), AudioContainer.mp3);
    });

    test('a bare MPEG frame sync means MP3', () {
      expect(AudioContainerReader.detect(_mp3Bare()), AudioContainer.mp3);
    });

    test('ftyp at offset four means MP4', () {
      // The exact case that corrupted files: nothing at offset 0 says "MP4",
      // which is why a check for `ID3` alone could not see it.
      expect(AudioContainerReader.detect(_m4aHeader()), AudioContainer.mp4);
    });

    test('the other containers are named too', () {
      Uint8List head(String magic, [String? at8]) => Uint8List.fromList([
        ...ascii.encode(magic),
        ...List<int>.filled(4, 0),
        ...ascii.encode(at8 ?? '    '),
      ]);

      expect(AudioContainerReader.detect(head('fLaC')), AudioContainer.flac);
      expect(AudioContainerReader.detect(head('OggS')), AudioContainer.ogg);
      expect(
        AudioContainerReader.detect(head('RIFF', 'WAVE')),
        AudioContainer.wav,
      );
      expect(AudioContainerReader.detect(_wmaHeader()), AudioContainer.wma);
    });

    test('anything else is unknown, and unknown is still writable', () {
      // Not refused on purpose: an MP3 with junk before its first frame lands
      // here, and MP3 writing is proven. Refusing the unidentified would trade
      // a known bug for an unknown regression.
      final odd = Uint8List.fromList(List<int>.filled(64, 0x42));
      expect(AudioContainerReader.detect(odd), AudioContainer.unknown);
      expect(AudioContainer.unknown.isWritable, isTrue);
    });

    test('a truncated file does not throw', () {
      expect(
        AudioContainerReader.detect(Uint8List.fromList([0x49])),
        AudioContainer.unknown,
      );
      expect(AudioContainerReader.detect(Uint8List(0)), AudioContainer.unknown);
    });
  });

  group('the writer refuses what it would break', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('musync_container_');
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    Future<File> fixture(String name, Uint8List bytes) async {
      final file = File('${tempDir.path}${Platform.pathSeparator}$name');
      await file.writeAsBytes(bytes);
      return file;
    }

    final lyrics = SyncedLyrics([
      const LyricLine(timestamp: Duration(seconds: 1), text: 'Une'),
    ]);

    test('an M4A is written via the M4A writer, not refused', () async {
      // M4A lyrics go in the ©lyr atom (see m4a_writer.dart); the old refusal
      // was replaced by a safe writer.
      final original = _validM4a();
      final file = await fixture('track.m4a', original);

      await Id3Writer.writeLyrics(file.path, synced: lyrics);

      // The file grew (lyrics atom added) and still starts with ftyp.
      final bytes = await file.readAsBytes();
      expect(bytes.length, greaterThan(original.length));
      expect(String.fromCharCodes(bytes.sublist(4, 8)), 'ftyp');
    });

    test(
      'the refusal names the format, so the message is actionable',
      () async {
        final bytes = Uint8List.fromList([
          ...ascii.encode('fLaC'),
          ...List<int>.generate(512, (i) => i % 256),
        ]);
        final file = await fixture('track.flac', bytes);

        try {
          await Id3Writer.writeLyrics(file.path, synced: lyrics);
          fail('devrait refuser');
        } on Id3WriteException catch (e) {
          expect(e.message, contains('FLAC'));
          expect(e.message, contains('MP3'));
        }
      },
    );

    test('an M4A named .mp3 is written as M4A', () async {
      // The extension is the one thing a user can get wrong by accident, so the
      // check reads the file's own bytes rather than its name — and M4A bytes
      // take the M4A writer whatever the extension says.
      final original = _validM4a();
      final file = await fixture('menteur.mp3', original);

      await Id3Writer.writeLyrics(file.path, synced: lyrics);

      final bytes = await file.readAsBytes();
      expect(bytes.length, greaterThan(original.length));
      expect(String.fromCharCodes(bytes.sublist(4, 8)), 'ftyp');
    });

    test('FLAC, Ogg, WAV and WMA are refused as well', () async {
      // Le WAV n'est pas un simple magic en tête de fichier : `RIFF` +
      // 4 octets de taille + `WAVE`. Le titre du test l'annonçait, la
      // boucle ne le couvrait pas.
      final magics = <String, Uint8List>{
        'fLaC': Uint8List.fromList([
          ...ascii.encode('fLaC'),
          ...List<int>.generate(512, (i) => i % 256),
        ]),
        'OggS': Uint8List.fromList([
          ...ascii.encode('OggS'),
          ...List<int>.generate(512, (i) => i % 256),
        ]),
        'WAV': Uint8List.fromList([
          ...ascii.encode('RIFF'),
          0, 0, 0, 0, // taille du chunk (ignorée ici)
          ...ascii.encode('WAVE'),
          ...List<int>.generate(512, (i) => i % 256),
        ]),
        'WMA': _wmaHeader(),
      };
      for (final entry in magics.entries) {
        final file = await fixture('x_${entry.key}', entry.value);

        await expectLater(
          () => Id3Writer.writeLyrics(file.path, synced: lyrics),
          throwsA(isA<Id3WriteException>()),
        );
        await expectLater(
          () => Id3Writer.writeMetadata(file.path, emptyTrackMetadata),
          throwsA(isA<Id3WriteException>()),
        );
        expect(await file.readAsBytes(), entry.value);
      }
    });

    test('an MP3 still writes', () async {
      // The refusal must not have cost the thing the app is for.
      final file = await fixture('ok.mp3', _mp3WithTag());

      await Id3Writer.writeLyrics(file.path, synced: lyrics);

      expect(await file.length(), greaterThan(_mp3WithTag().length));
    });

    test('a tagless MP3 still writes', () async {
      final file = await fixture('bare.mp3', _mp3Bare());
      final original = _mp3Bare();

      await Id3Writer.writeLyrics(file.path, synced: lyrics);

      final after = await file.readAsBytes();
      expect(AudioContainerReader.detect(after), AudioContainer.mp3);
      // That assertion alone was already true before the write: it proved
      // only that `writeLyrics` did not throw. The write itself is proven
      // by the file growing and the lyrics reading back.
      expect(after.length, greaterThan(original.length));
      final reread = await Id3Reader.readLyrics(file.path);
      expect(
        reread.synced?.lines.map((l) => l.text).toList(),
        ['Une'],
      );
      expect(
        reread.synced?.lines.map((l) => l.timestamp).toList(),
        [const Duration(seconds: 1)],
      );
    });
  });
}
