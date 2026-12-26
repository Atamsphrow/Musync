/// PC : les fichiers de l'instrumental d'un morceau.
library;

import 'dart:io';

/// What is kept of a song without its voice, under one [name] in [folder].
class InstrumentalFiles {
  const InstrumentalFiles(this.folder, this.name);

  final String folder;
  final String name;

  File _file(String suffix) =>
      File('$folder${Platform.pathSeparator}$name$suffix');

  /// The song without its voice, as far as the work has got: before that it
  /// is the song as it is.
  File get instrumental => _file('.wav');

  /// The voice alone, mono at 16 kHz, for Whisper. Written last: when it is
  /// there, [instrumental] is complete.
  File get voice => _file('.voice.wav');

  /// The decoded song, only there during the work.
  File get original => _file('.original.wav');

  File get voiceInProgress => _file('.voice.part');
}
