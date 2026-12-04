/// La sélection multiple de la bibliothèque : un appui long sur un morceau
/// l'ouvre, puis chaque appui ajoute ou retire un morceau.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/library/data/models/song.dart';

/// Les morceaux sélectionnés, dans l'ordre où ils l'ont été — l'ordre de
/// lecture de « Jouer ». Vide : pas de sélection en cours.
class LibrarySelection extends Notifier<Map<String, Song>> {
  @override
  Map<String, Song> build() => const {};

  bool get active => state.isNotEmpty;

  bool contains(Song song) => state.containsKey(song.filePath);

  /// Ajoute [song], ou le retire s'il y est déjà. Retirer le dernier ferme
  /// la sélection.
  void toggle(Song song) {
    final next = Map<String, Song>.of(state);
    if (next.remove(song.filePath) == null) next[song.filePath] = song;
    state = Map.unmodifiable(next);
  }

  /// Sélectionne tous [songs] (en plus de ceux déjà choisis) ; s'ils le sont
  /// déjà tous, les retire — « Tout sélectionner » fait aller-retour.
  void toggleAll(List<Song> songs) {
    final allIn = songs.every((s) => state.containsKey(s.filePath));
    final next = Map<String, Song>.of(state);
    if (allIn) {
      for (final s in songs) {
        next.remove(s.filePath);
      }
    } else {
      for (final s in songs) {
        next.putIfAbsent(s.filePath, () => s);
      }
    }
    state = Map.unmodifiable(next);
  }

  void clear() {
    if (state.isNotEmpty) state = const {};
  }
}

final librarySelectionProvider =
    NotifierProvider<LibrarySelection, Map<String, Song>>(LibrarySelection.new);
