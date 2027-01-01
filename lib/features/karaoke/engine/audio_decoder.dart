/// PC : décode un morceau avec libmpv, le moteur qui le joue.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';

/// The song could not be read: missing, damaged, protected.
class UnreadableSong implements Exception {
  const UnreadableSong(this.message);

  final String message;

  @override
  String toString() => 'UnreadableSong: $message';
}

/// Decodes [song] into [wav]: 16-bit stereo at 44.1 kHz, what Demucs takes.
///
/// With the engine that plays the song, so that the two never drift apart:
/// both skip the same silence at the start of an MP3. Blocks its isolate;
/// throws [UnreadableSong].
///
/// The process works in the folder of [wav] meanwhile. libmpv for Windows
/// loses the accents of the file it writes, and the user's name may have some:
/// it is given a plain name, without the folder.
void decodeAudio({
  required String libmpv,
  required String song,
  required File wav,
}) {
  final folder = Directory.current;
  Directory.current = wav.parent;
  try {
    _decode(libmpv, song, wav.uri.pathSegments.last);
  } finally {
    Directory.current = folder;
  }
}

void _decode(String libmpv, String song, String wav) {
  final mpv = MPV(DynamicLibrary.open(libmpv));
  final player = mpv.mpv_create();
  if (player == nullptr) throw StateError('libmpv did not start');
  try {
    using((arena) {
      Pointer<Int8> text(String value) =>
          value.toNativeUtf8(allocator: arena).cast();
      const options = {
        'config': 'no',
        'load-scripts': 'no',
        'ytdl': 'no',
        'sub-auto': 'no',
        'audio-file-auto': 'no',
        'vid': 'no',
        'ao': 'pcm',
        'audio-samplerate': '44100',
        'audio-channels': 'stereo',
        'audio-format': 's16',
      };
      for (final MapEntry(:key, :value) in {
        ...options,
        'ao-pcm-file': wav,
      }.entries) {
        mpv.mpv_set_option_string(player, text(key), text(value));
      }
      if (mpv.mpv_initialize(player) < 0) {
        throw StateError('libmpv did not start');
      }
      final command = arena<Pointer<Int8>>(3);
      command[0] = text('loadfile');
      command[1] = text(song);
      command[2] = nullptr;
      mpv.mpv_command(player, command);
      while (true) {
        final event = mpv.mpv_wait_event(player, -1).ref;
        if (event.event_id != mpv_event_id.MPV_EVENT_END_FILE) continue;
        final end = event.data.cast<mpv_event_end_file>().ref;
        if (end.reason == mpv_end_file_reason.MPV_END_FILE_REASON_EOF) return;
        throw UnreadableSong(
          mpv.mpv_error_string(end.error).cast<Utf8>().toDartString(),
        );
      }
    });
  } finally {
    // Ends the WAV file too.
    mpv.mpv_terminate_destroy(player);
  }
}
