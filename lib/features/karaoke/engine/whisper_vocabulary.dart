/// PC : les « jetons » de Whisper, ces bouts de mots qu'il lit et écrit.
library;

import 'dart:convert';
import 'dart:io';

/// The file of a vocabulary is damaged or missing.
class UnreadableVocabulary implements Exception {
  const UnreadableVocabulary(this.message);

  final String message;

  @override
  String toString() => 'UnreadableVocabulary: $message';
}

/// Text turned into Whisper's tokens and back.
class WhisperVocabulary {
  WhisperVocabulary._(this._ids, this._ranks, this._special)
    : _texts = {for (final entry in _ids.entries) entry.value: entry.key};

  /// Reads the `tokenizer.json` published with the network.
  factory WhisperVocabulary.read(File file) {
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    } on Exception catch (error) {
      throw UnreadableVocabulary('$error');
    }
    final model = json['model'] as Map<String, dynamic>;
    return WhisperVocabulary._(
      (model['vocab'] as Map<String, dynamic>).cast<String, int>(),
      {
        for (final (rank, pair) in (model['merges'] as List).indexed)
          pair as String: rank,
      },
      {
        for (final token
            in (json['added_tokens'] as List).cast<Map<String, dynamic>>())
          token['content'] as String: token['id'] as int,
      },
    );
  }

  /// In here a token's text has one character per byte, see [_characters].
  final Map<String, int> _ids;
  final Map<int, String> _texts;
  final Map<String, int> _ranks;
  final Map<String, int> _special;

  late final int start = _special['<|startoftranscript|>']!;
  late final int end = _special['<|endoftext|>']!;
  late final int transcribe = _special['<|transcribe|>']!;
  late final int noTimes = _special['<|notimestamps|>']!;

  /// « 0.00 s ». The next ones follow, every [timeStep].
  late final int firstTime = noTimes + 1;
  static const double timeStep = 0.02;

  /// What says that nobody sings: it has two names.
  late final int nobody =
      _special['<|nospeech|>'] ?? _special['<|nocaptions|>']!;

  /// The tokens of the languages, by code: « fr », « mg ».
  late final Map<String, int> languages = {
    for (final MapEntry(:key, :value) in _special.entries)
      if (value > start && value < _special['<|translate|>']!)
        key.substring(2, key.length - 2): value,
  };

  static final RegExp _pieces = RegExp(
    r"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\s\p{L}\p{N}]+|\s+",
    unicode: true,
  );

  List<int> encode(String text) => [
    for (final piece in _pieces.allMatches(text)) ..._merged(piece[0]!),
  ];

  /// [piece] byte by byte, then put together pair by pair, in the order
  /// Whisper learnt them.
  List<int> _merged(String piece) {
    var parts = [for (final byte in utf8.encode(piece)) _characters[byte]];
    while (parts.length > 1) {
      var (best, at) = (_ranks.length, -1);
      for (var i = 0; i + 1 < parts.length; i++) {
        final rank = _ranks['${parts[i]} ${parts[i + 1]}'];
        if (rank != null && rank < best) (best, at) = (rank, i);
      }
      if (at < 0) break;
      parts = [
        ...parts.take(at),
        parts[at] + parts[at + 1],
        ...parts.skip(at + 2),
      ];
    }
    return [for (final part in parts) _ids[part]!];
  }

  String decode(Iterable<int> tokens) =>
      utf8.decode(bytesOf(tokens), allowMalformed: true);

  /// Whether [tokens] end between two characters, not inside one.
  bool isWhole(Iterable<int> tokens) {
    try {
      utf8.decode(bytesOf(tokens));
      return true;
    } on FormatException {
      return false;
    }
  }

  /// The text of [tokens] in UTF-8, without their times.
  List<int> bytesOf(Iterable<int> tokens) => [
    for (final token in tokens)
      if (_texts[token] case final text? when token < end)
        for (final character in text.split('')) _bytesOf[character]!,
  ];

  /// Whether [token] begins with a space, that is to say begins a word.
  bool beginsWord(int token) =>
      _texts[token]?.startsWith(_characters[0x20]) ?? false;

  /// The character that stands for each byte: itself when it can be seen, one
  /// from U+0100 on otherwise.
  static final List<String> _characters = () {
    var hidden = 0x100;
    return [
      for (var byte = 0; byte < 256; byte++)
        String.fromCharCode(
          byte > 0x20 && byte < 0x7F ||
                  byte > 0xA0 && byte < 0x100 && byte != 0xAD
              ? byte
              : hidden++,
        ),
    ];
  }();

  static final Map<String, int> _bytesOf = {
    for (final (byte, character) in _characters.indexed) character: byte,
  };
}
