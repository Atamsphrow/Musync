/// Ce que le nettoyage des titres propose pour un morceau : le titre et
/// l'artiste qu'on tire du nom de fichier ou du titre lui-même, quand les
/// tags portent la décoration d'un téléchargeur (« Artiste - Titre
/// (Official Music Video) », « (256k) », artiste inconnu…).
///
/// Mêmes règles que le pré-remplissage de la recherche de paroles
/// (`prefillTitle` / `prefillArtist`) : un vrai titre reste tel quel.
library;

import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/lyrics/data/filename_guess.dart';
import 'package:musync/features/lyrics/data/lyrics_confidence.dart';
import 'package:musync/features/lyrics/data/search_prefill.dart';

/// Une correction proposée. [title] / [artist] null : ce champ ne change pas.
class TagCleanupProposal {
  final Song song;
  final String? title;
  final String? artist;

  /// Vrai quand la proposition vient de l'IA plutôt que des règles.
  final bool fromAi;

  const TagCleanupProposal({
    required this.song,
    this.title,
    this.artist,
    this.fromAi = false,
  });

  String get newTitle => title ?? song.title;
  String get newArtist => artist ?? song.artist;

  TagCleanupProposal copyWith({String? title, String? artist}) =>
      TagCleanupProposal(
        song: song,
        title: _changed(title ?? newTitle, song.title),
        artist: _changed(artist ?? newArtist, song.artist),
        fromAi: fromAi,
      );
}

bool _isPlaceholder(String value) =>
    MusicScanner.isUnknown(value) || isPlaceholderLyricsText(value);

/// [proposed] s'il diffère de [current] et dit quelque chose, sinon null.
String? _changed(String proposed, String current) {
  final value = proposed.trim();
  if (value.isEmpty || _isPlaceholder(value)) return null;
  return value == current.trim() ? null : value;
}

/// Le nom de fichier, ou à défaut le titre lui-même quand il contient
/// « Artiste - Titre » : ce qu'il dit du morceau.
FilenameGuess _guessFor(Song song) {
  final fromFile = FilenameParser.parse(song.filePath);
  if (fromFile.title.trim().isNotEmpty && fromFile.artist.trim().isNotEmpty) {
    return fromFile;
  }
  // « .mp3 » ajouté : sans lui, « Vol. 2 » perdrait « . 2 » comme une
  // extension.
  final fromTitle = FilenameParser.parse('${song.title}.mp3');
  if (fromTitle.title.trim().isNotEmpty &&
      fromTitle.artist.trim().isNotEmpty) {
    return fromTitle;
  }
  return fromFile;
}

/// La correction proposée pour [song], ou null quand ses tags sont propres
/// ou que rien ne permet de faire mieux.
TagCleanupProposal? proposeTagCleanup(Song song) {
  final guess = _guessFor(song);
  final title = _changed(
    prefillTitle(song.title, filePath: song.filePath, guess: guess),
    song.title,
  );
  final artist = _changed(prefillArtist(song.artist, guess: guess), song.artist);
  if (title == null && artist == null) return null;
  return TagCleanupProposal(song: song, title: title, artist: artist);
}

/// Vrai quand les tags de [song] restent visiblement incomplets sans
/// proposition des règles : l'IA peut alors être consultée.
bool needsAiCleanup(Song song) =>
    _isPlaceholder(song.artist) || _isPlaceholder(song.title);

/// La proposition de l'IA ([guess], lu du nom de fichier), ou null si elle
/// n'apporte rien.
TagCleanupProposal? proposalFromAi(Song song, FilenameGuess guess) {
  final title = _changed(guess.title, song.title);
  final artist = _changed(guess.artist, song.artist);
  if (title == null && artist == null) return null;
  return TagCleanupProposal(
    song: song,
    title: title,
    artist: artist,
    fromAi: true,
  );
}
