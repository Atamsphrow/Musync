/// PC : ce que la petite fenêtre de paroles affiche.
///
/// The window runs in an engine of its own, with no player and no settings:
/// this is all it knows.
library;

import 'package:flutter/foundation.dart';

/// A word of the line: its first letter and the one after its last, then when
/// it starts and ends, in milliseconds of the song.
typedef FloatingWord = ({int from, int to, int start, int end});

@immutable
class FloatingLyricsContent {
  const FloatingLyricsContent({
    this.title = '',
    this.artist = '',
    this.line,
    this.index,
    this.words = const [],
    this.reached = 0,
    this.isSwept = false,
    this.position = 0,
    this.next = '',
    this.playing = false,
    this.fontScale = 1,
    this.italic = false,
    this.serif = false,
    this.color = 0xFFFFFFFF,
    this.background = 0xFF1B1C20,
  });

  /// Read back from [toMap]; whatever is missing or of another type keeps its
  /// default.
  factory FloatingLyricsContent.fromMap(Map<Object?, Object?> map) {
    const none = FloatingLyricsContent();
    T read<T>(String key, T otherwise) {
      final value = map[key];
      return value is T ? value : otherwise;
    }

    return FloatingLyricsContent(
      title: read('title', none.title),
      artist: read('artist', none.artist),
      line: read('line', none.line),
      index: read('index', none.index),
      words: _wordsFrom(map['words']),
      reached: read('reached', none.reached),
      isSwept: read('isSwept', none.isSwept),
      position: read('position', none.position),
      next: read('next', none.next),
      playing: read('playing', none.playing),
      fontScale: read('fontScale', none.fontScale),
      italic: read('italic', none.italic),
      serif: read('serif', none.serif),
      color: read('color', none.color),
      background: read('background', none.background),
    );
  }

  static List<FloatingWord> _wordsFrom(Object? flat) {
    if (flat is! List) return const [];
    final numbers = flat.whereType<int>().toList();
    return [
      for (var i = 0; i + 3 < numbers.length; i += 4)
        (
          from: numbers[i],
          to: numbers[i + 1],
          start: numbers[i + 2],
          end: numbers[i + 3],
        ),
    ];
  }

  final String title;
  final String artist;

  /// The line being sung; null when there is none to follow — the title and
  /// the artist take its place.
  final String? line;

  /// Its place in the song: a line may be sung twice in a row.
  final int? index;

  /// Its words, when they light up one after the other; empty when it lights
  /// as a whole.
  final List<FloatingWord> words;

  /// How many of [words] have started.
  final int reached;

  /// Whether each of [words] fills as it is sung, rather than at once: as in
  /// Musync itself.
  final bool isSwept;

  /// Where the song was when this was sent, in milliseconds.
  final int position;

  final String next;
  final bool playing;

  /// The user's « Taille du texte », style and colour of the lyrics.
  final double fontScale;
  final bool italic;
  final bool serif;
  final int color;

  /// From the cover, always dark: the window floats over anything.
  final int background;

  Map<String, Object?> toMap() => {
    'title': title,
    'artist': artist,
    'line': line,
    'index': index,
    'words': [
      for (final word in words) ...[word.from, word.to, word.start, word.end],
    ],
    'reached': reached,
    'isSwept': isSwept,
    'position': position,
    'next': next,
    'playing': playing,
    'fontScale': fontScale,
    'italic': italic,
    'serif': serif,
    'color': color,
    'background': background,
  };

  Map<String, Object?> get _single => toMap()..remove('words');

  @override
  bool operator ==(Object other) =>
      other is FloatingLyricsContent &&
      listEquals(words, other.words) &&
      mapEquals(_single, other._single);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(words), Object.hashAll(_single.values));
}
