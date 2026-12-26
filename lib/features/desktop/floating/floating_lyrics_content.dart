/// PC : ce que la petite fenêtre de paroles affiche.
///
/// The window runs in an engine of its own, with no player and no settings:
/// this is all it knows.
library;

import 'package:flutter/foundation.dart';

@immutable
class FloatingLyricsContent {
  const FloatingLyricsContent({
    this.title = '',
    this.artist = '',
    this.line,
    this.sung,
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
      sung: read('sung', none.sung),
      next: read('next', none.next),
      playing: read('playing', none.playing),
      fontScale: read('fontScale', none.fontScale),
      italic: read('italic', none.italic),
      serif: read('serif', none.serif),
      color: read('color', none.color),
      background: read('background', none.background),
    );
  }

  final String title;
  final String artist;

  /// The line being sung; null when there is none to follow — the title and
  /// the artist take its place.
  final String? line;

  /// How many characters of [line] have been sung, or null when it lights as
  /// a whole.
  final int? sung;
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
    'sung': sung,
    'next': next,
    'playing': playing,
    'fontScale': fontScale,
    'italic': italic,
    'serif': serif,
    'color': color,
    'background': background,
  };

  @override
  bool operator ==(Object other) =>
      other is FloatingLyricsContent && mapEquals(toMap(), other.toMap());

  @override
  int get hashCode => Object.hashAll(toMap().values);
}
