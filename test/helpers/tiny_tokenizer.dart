/// Un « tokenizer.json » minuscule, de la forme de celui de Whisper.
library;

import 'dart:convert';

/// Every byte of simple words on its own, then a few syllables, as Whisper's
/// file has them: « Ġ » stands for a space, « Ã© » for the two bytes of « é ».
String tinyTokenizer() {
  final letters = [
    for (var c = 0x21; c < 0x7F; c++) String.fromCharCode(c),
    'Ġ', 'Ã', '©', //
  ];
  const merges = ['l a', 'Ġ v', 'i e', 'Ġv ie', 'Ġ la'];
  final words = [...letters, for (final pair in merges) pair.split(' ').join()];
  const special = [
    '<|endoftext|>',
    '<|startoftranscript|>',
    '<|en|>',
    '<|mg|>',
    '<|translate|>',
    '<|transcribe|>',
    '<|nocaptions|>',
    '<|notimestamps|>',
  ];
  return jsonEncode({
    'model': {
      'vocab': {for (final (id, word) in words.indexed) word: id},
      'merges': merges,
    },
    'added_tokens': [
      for (final (i, name) in special.indexed)
        {'id': words.length + i, 'content': name},
    ],
  });
}
