/// PC : ce qui n'a pas marché dans le processus de calcul du karaoké.
library;

import 'dart:io';

import 'package:musync/features/karaoke/engine/audio_decoder.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

WorkFailure causeOf(Object error) => switch (error) {
  _ when _speaksOfMemory.hasMatch('$error') => .memory,
  OnnxException() || UnreadableVocabulary() => .model,
  UnreadableSong() => .song,
  NoLyricsHeard() => .silence,
  UnknownLanguage() => .language,
  FileSystemException() => .disk,
  _ => .other,
};

final RegExp _speaksOfMemory = RegExp(
  'allocat|out ?of ?memory',
  caseSensitive: false,
);
