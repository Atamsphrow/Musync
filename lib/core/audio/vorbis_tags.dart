/// Titre, artiste, album, pochette et durée des FLAC, Ogg Vorbis et Opus.
///
/// Sur Android, MediaStore les donne. Sur PC, il faut les lire dans le
/// fichier. Lecture seule ; un fichier illisible donne des valeurs nulles,
/// jamais une exception.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef VorbisInfo = ({
  String? title,
  String? artist,
  String? album,
  Duration? duration,
  Uint8List? picture,
});

abstract final class VorbisTagReader {
  static const VorbisInfo _none = (
    title: null,
    artist: null,
    album: null,
    duration: null,
    picture: null,
  );

  /// Largest metadata block or header packet worth loading.
  static const int _maxBlock = 24 * 1024 * 1024;

  /// Enough of an Ogg file's end to hold its last page (64 KB at most).
  static const int _oggTail = 66 * 1024;

  /// [withPicture] false skips the cover, which is most of the bytes.
  static Future<VorbisInfo> read(
    String path, {
    bool withPicture = false,
  }) async {
    RandomAccessFile? handle;
    try {
      handle = await File(path).open();
      final magic = await handle.read(4);
      if (magic.length < 4) return _none;
      return switch (latin1.decode(magic)) {
        'fLaC' => await _readFlac(handle, withPicture),
        'OggS' => await _readOgg(handle, withPicture),
        _ => _none,
      };
    } on Exception {
      return _none;
    } on RangeError {
      return _none; // A length in the file points outside of it.
    } finally {
      await handle?.close();
    }
  }

  static Future<VorbisInfo> _readFlac(
    RandomAccessFile handle,
    bool withPicture,
  ) async {
    var tags = const <String, String>{};
    Duration? duration;
    Uint8List? picture;
    var last = false;
    while (!last) {
      final head = await handle.read(4);
      if (head.length < 4) break;
      last = head[0] & 0x80 != 0;
      final type = head[0] & 0x7F;
      final size = head[1] << 16 | head[2] << 8 | head[3];
      final wanted =
          type == 0 || type == 4 || (type == 6 && withPicture && picture == null);
      if (!wanted) {
        await handle.setPosition(await handle.position() + size);
        continue;
      }
      final body = await handle.read(size);
      if (body.length < size) break;
      if (type == 0) duration = _flacDuration(body);
      if (type == 4) tags = _comments(body);
      if (type == 6) picture = _picture(body);
    }
    return _info(tags, duration, withPicture ? picture : null, withPicture);
  }

  static Duration? _flacDuration(Uint8List info) {
    final rate = info[10] << 12 | info[11] << 4 | info[12] >> 4;
    final samples =
        (info[13] & 0x0F) << 32 |
        info[14] << 24 |
        info[15] << 16 |
        info[16] << 8 |
        info[17];
    return _duration(samples, rate);
  }

  static Future<VorbisInfo> _readOgg(
    RandomAccessFile handle,
    bool withPicture,
  ) async {
    await handle.setPosition(0);
    final packets = await _firstPackets(handle, 2);
    if (packets.length < 2) return _none;
    final [head, comments] = packets;
    final int rate;
    var skip = 0;
    final int tagsAt;
    if (_startsWith(head, 'OpusHead')) {
      rate = 48000; // Opus counts its samples at 48 kHz, always.
      skip = head[10] | head[11] << 8;
      tagsAt = 8;
    } else if (_startsWith(head, '\x01vorbis')) {
      rate = ByteData.sublistView(head).getUint32(12, Endian.little);
      tagsAt = 7;
    } else {
      return _none;
    }
    final tags = _comments(Uint8List.sublistView(comments, tagsAt));
    final samples = await _lastGranule(handle);
    return _info(
      tags,
      samples == null ? null : _duration(samples - skip, rate),
      null,
      withPicture,
    );
  }

  /// The first [count] packets, reassembled across pages.
  static Future<List<Uint8List>> _firstPackets(
    RandomAccessFile handle,
    int count,
  ) async {
    final packets = <Uint8List>[];
    var current = BytesBuilder(copy: false);
    while (packets.length < count) {
      final head = await handle.read(27);
      if (head.length < 27 || !_startsWith(head, 'OggS')) break;
      final segments = await handle.read(head[26]);
      for (final size in segments) {
        if (size > 0) current.add(await handle.read(size));
        if (current.length > _maxBlock) return packets;
        if (size == 255) continue;
        packets.add(current.takeBytes());
        if (packets.length == count) break;
      }
    }
    return packets;
  }

  static Future<int?> _lastGranule(RandomAccessFile handle) async {
    final length = await handle.length();
    final start = length > _oggTail ? length - _oggTail : 0;
    await handle.setPosition(start);
    final tail = await handle.read(length - start);
    for (var i = tail.length - 27; i >= 0; i--) {
      if (tail[i] == 0x4F && _startsWith(tail, 'OggS', i)) {
        final granule =
            ByteData.sublistView(tail).getInt64(i + 6, Endian.little);
        if (granule > 0) return granule;
      }
    }
    return null;
  }

  static VorbisInfo _info(
    Map<String, String> tags,
    Duration? duration,
    Uint8List? picture,
    bool withPicture,
  ) {
    final embedded = tags['METADATA_BLOCK_PICTURE'];
    return (
      title: tags['TITLE'],
      artist: tags['ARTIST'],
      album: tags['ALBUM'],
      duration: duration,
      picture: picture ??
          (withPicture && embedded != null
              ? _picture(base64.decode(base64.normalize(embedded)))
              : null),
    );
  }

  static Duration? _duration(int samples, int rate) => samples <= 0 || rate <= 0
      ? null
      : Duration(microseconds: (samples * 1000000 / rate).round());

  /// `NAME=value` pairs, names upper-cased; the first of a repeated name.
  static Map<String, String> _comments(Uint8List body) {
    final data = ByteData.sublistView(body);
    var at = 4 + data.getUint32(0, Endian.little);
    final count = data.getUint32(at, Endian.little);
    at += 4;
    final tags = <String, String>{};
    for (var i = 0; i < count; i++) {
      final size = data.getUint32(at, Endian.little);
      at += 4;
      final text = utf8.decode(
        Uint8List.sublistView(body, at, at + size),
        allowMalformed: true,
      );
      at += size;
      final equals = text.indexOf('=');
      if (equals <= 0) continue;
      final value = text.substring(equals + 1).trim();
      if (value.isEmpty) continue;
      tags.putIfAbsent(text.substring(0, equals).toUpperCase(), () => value);
    }
    return tags;
  }

  /// The image of a FLAC picture block.
  static Uint8List _picture(Uint8List body) {
    final data = ByteData.sublistView(body);
    var at = 4; // picture type
    at += 4 + data.getUint32(at); // MIME type
    at += 4 + data.getUint32(at); // description
    at += 16; // width, height, depth, colours
    final size = data.getUint32(at);
    return Uint8List.sublistView(body, at + 4, at + 4 + size);
  }

  static bool _startsWith(Uint8List bytes, String text, [int at = 0]) {
    if (at + text.length > bytes.length) return false;
    for (var i = 0; i < text.length; i++) {
      if (bytes[at + i] != text.codeUnitAt(i)) return false;
    }
    return true;
  }
}
