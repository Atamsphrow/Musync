/// PC : un fichier WAV 16 bits, lu et réécrit par morceaux.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// The sound of a WAV file, 16 bits per sample, read or written anywhere.
class PcmFile {
  PcmFile._(this._file, this._start, this.channels, this.rate, this.length);

  /// Creates [file], [length] samples of silence long.
  factory PcmFile.create(
    File file, {
    required int channels,
    required int rate,
    required int length,
  }) {
    final size = length * channels * _sampleSize;
    final header = ByteData(_headerSize);
    void text(int at, String value) {
      for (var i = 0; i < value.length; i++) {
        header.setUint8(at + i, value.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    header.setUint32(4, _headerSize - 8 + size, Endian.little);
    text(8, 'WAVEfmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, rate, Endian.little);
    header.setUint32(28, rate * channels * _sampleSize, Endian.little);
    header.setUint16(32, channels * _sampleSize, Endian.little);
    header.setUint16(34, 8 * _sampleSize, Endian.little);
    text(36, 'data');
    header.setUint32(40, size, Endian.little);
    final opened = file.openSync(mode: FileMode.write)
      ..writeFromSync(header.buffer.asUint8List())
      ..truncateSync(_headerSize + size);
    return PcmFile._(opened, _headerSize, channels, rate, length);
  }

  /// Opens [file], for writing too when [writable].
  factory PcmFile.open(File file, {bool writable = false}) {
    final opened = file.openSync(
      mode: writable ? FileMode.append : FileMode.read,
    );
    try {
      return _read(opened);
    } on Object {
      opened.closeSync();
      rethrow;
    }
  }

  static PcmFile _read(RandomAccessFile opened) {
    final size = opened.lengthSync();
    ByteData at(int position, int count) {
      opened.setPositionSync(position);
      final bytes = opened.readSync(count);
      if (bytes.length < count) {
        throw FileSystemException('Not a whole WAV file', opened.path);
      }
      return ByteData.sublistView(bytes);
    }

    String tag(ByteData data, int from) => String.fromCharCodes(
      Uint8List.sublistView(data, from, from + 4),
    );

    final riff = at(0, 12);
    if (tag(riff, 0) != 'RIFF' || tag(riff, 8) != 'WAVE') {
      throw FileSystemException('Not a WAV file', opened.path);
    }
    var (channels, rate) = (0, 0);
    for (var position = 12; ; ) {
      final chunk = at(position, 8);
      final length = chunk.getUint32(4, Endian.little);
      position += 8;
      switch (tag(chunk, 0)) {
        case 'fmt ':
          final format = at(position, 16);
          channels = format.getUint16(2, Endian.little);
          rate = format.getUint32(4, Endian.little);
          if (format.getUint16(14, Endian.little) != 8 * _sampleSize) {
            throw FileSystemException('Not a 16-bit WAV file', opened.path);
          }
        case 'data':
          final sound = math.min(length, size - position);
          return PcmFile._(
            opened,
            position,
            channels,
            rate,
            sound ~/ (channels * _sampleSize),
          );
      }
      position += length + (length & 1);
    }
  }

  static const int _headerSize = 44;
  static const int _sampleSize = 2;

  final RandomAccessFile _file;
  final int _start;
  final int channels;
  final int rate;

  /// In samples per channel.
  final int length;

  int _position(int sample) => _start + sample * channels * _sampleSize;

  /// [count] samples from [from] on, channel after channel in each: silence
  /// before the beginning and past the end.
  Int16List read(int from, int count) {
    final samples = Int16List(count * channels);
    final first = math.max(0, from);
    final last = math.min(length, from + count);
    if (last <= first) return samples;
    _file.setPositionSync(_position(first));
    final bytes = Uint8List.sublistView(samples);
    final offset = (first - from) * channels * _sampleSize;
    _file.readIntoSync(
      bytes,
      offset,
      offset + (last - first) * channels * _sampleSize,
    );
    return samples;
  }

  void write(int from, Int16List samples) {
    _file
      ..setPositionSync(_position(from))
      ..writeFromSync(Uint8List.sublistView(samples));
  }

  void close() => _file.closeSync();
}
