/// PC : la tonalité choisie pour chaque morceau, pour le chanter à sa
/// hauteur.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/data/karaoke_names.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How many semitones above its own key each song is to be sung (below, under
/// zero), by [karaokePrefixOf] its path. Those sung in their own are not in.
final songKeysProvider =
    AsyncNotifierProvider<SongKeysNotifier, Map<String, int>>(
      SongKeysNotifier.new,
    );

/// The key of the song being played.
final currentKeyProvider = Provider<int>((ref) {
  ref.watch(songKeysProvider);
  final song = ref.watch(currentSongProvider);
  return song == null
      ? 0
      : ref.read(songKeysProvider.notifier).keyOf(song.filePath);
});

class SongKeysNotifier extends AsyncNotifier<Map<String, int>> {
  /// Further, the instruments do not sound like themselves any more.
  static const int furthest = 6;
  static const String _prefsKey = 'karaoke_song_keys';

  @override
  Future<Map<String, int>> build() async {
    final prefs = await SharedPreferences.getInstance();
    return _keysIn(prefs.getString(_prefsKey));
  }

  int keyOf(String path) => state.valueOrNull?[karaokePrefixOf(path)] ?? 0;

  /// How many times higher than recorded the song at [path] is to be played.
  double pitchOf(String path) => math.pow(2, keyOf(path) / 12).toDouble();

  /// Has [song] sung in [key], or as near it as can be.
  Future<void> choose(Song song, int key) async {
    final name = karaokePrefixOf(song.filePath);
    await _save({
      ..._without(name, await future),
      if (key != 0) name: key.clamp(-furthest, furthest),
    });
  }

  /// The app renamed or moved [oldPath] to [newPath].
  Future<void> movePath(String oldPath, String newPath) async {
    final name = karaokePrefixOf(oldPath);
    final keys = await future;
    final key = keys[name];
    if (key == null) return;
    await _save({..._without(name, keys), karaokePrefixOf(newPath): key});
  }

  static Map<String, int> _without(String name, Map<String, int> keys) => {
    for (final MapEntry(key: other, :value) in keys.entries)
      if (other != name) other: value,
  };

  Future<void> _save(Map<String, int> keys) async {
    state = AsyncData(keys);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(keys));
  }

  static Map<String, int> _keysIn(String? saved) {
    final Object? json;
    try {
      json = jsonDecode(saved ?? '{}');
    } on FormatException {
      return const {};
    }
    if (json is! Map) return const {};
    return {
      for (final MapEntry(key: name, value: key) in json.entries)
        if (name is String && key is int && key.abs() <= furthest) name: key,
    };
  }
}
