/// PC : les paroles que Musync écrit ou cale lui-même, pour les morceaux qui
/// n'en ont pas de synchronisées.
library;

import 'dart:convert';

import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';

/// Where the words of [GeneratedLyrics] come from.
enum LyricsSource {
  /// The text of the file: only the times are Musync's.
  file,

  /// What Musync heard: the file has no text.
  heard,

  /// What Musync heard: the text of the file is not what is sung.
  heardInstead,
}

/// Lyrics that are not in the file: they can be shown like those that are.
///
/// While Musync is still listening, some lines may be waiting: nobody knows
/// yet when they are sung. Until then they go by the time of the next line
/// that has one, and so are never the one being sung.
class GeneratedLyrics extends SyncedLyrics {
  /// [hadText]: the file had a text to begin with.
  GeneratedLyrics(WrittenLyrics written, {required bool hadText})
    : language = written.language,
      source = written.isKnown
          ? .file
          : hadText
          ? .heardInstead
          : .heard,
      super(_linesOf(written.lines));

  /// When the lines are sung that wait after all the others.
  static const Duration _later = Duration(days: 1);

  static List<LyricLine> _linesOf(List<SungLine> lines) {
    var time = _later;
    final backwards = [
      for (final line in lines.reversed)
        _lineOf(
          line,
          time = line.words.isEmpty
              ? time
              : _durationOf(line.words.first.start),
        ),
    ];
    return backwards.reversed.toList();
  }

  static LyricLine _lineOf(SungLine line, Duration time) => LyricLine(
    timestamp: time,
    text: line.text,
    words: [
      for (final word in line.words)
        LyricWord(
          start: _durationOf(word.start),
          duration: _durationOf(word.end) - _durationOf(word.start),
          text: word.text,
        ),
    ],
  );

  static Duration _durationOf(double seconds) =>
      Duration(milliseconds: (seconds * 1000).round());

  /// The code of the language they are sung in.
  final String language;
  final LyricsSource source;

  /// Whether nobody knows yet when the line at [index] is sung.
  bool isWaiting(int index) => lines[index].words.isEmpty;

  @override
  bool operator ==(Object other) =>
      super == other && other is GeneratedLyrics && other.source == source;

  @override
  int get hashCode => Object.hash(super.hashCode, source);
}

/// The lines of [text] that may be sung: neither « [Refrain] », nor a line
/// without a letter.
List<String> sungLinesOf(String? text) => [
  for (final line in const LineSplitter().convert(text ?? ''))
    if (!_marker.hasMatch(line) && lettersOf(line).isNotEmpty) line.trim(),
];

final RegExp _marker = RegExp(r'^\s*\[[^\]]*\]\s*$');
