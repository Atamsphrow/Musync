/// PC : les dossiers où chercher la musique.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class MusicFoldersStore {
  static const String prefsKey = 'desktop_music_folders';

  const MusicFoldersStore({this.defaultFolder = _userMusicFolder});

  /// Used until the user chooses folders of their own.
  final String? Function() defaultFolder;

  /// The chosen folders; the user's own music folder until they choose.
  Future<List<String>> load() async {
    final stored = (await SharedPreferences.getInstance()).getStringList(
      prefsKey,
    );
    if (stored != null) return List.unmodifiable(stored);
    final music = defaultFolder();
    return [if (music != null && await Directory(music).exists()) music];
  }

  Future<void> save(List<String> folders) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList(prefsKey, folders)) {
      throw const FileSystemException('Dossiers de musique non enregistrés');
    }
  }

  /// [folders] with [added]: a folder already covered changes nothing, one
  /// that contains others replaces them. Pure.
  static List<String> withFolder(List<String> folders, String added) {
    final folder = p.normalize(added.trim());
    if (folders.any((f) => p.equals(f, folder) || p.isWithin(f, folder))) {
      return folders;
    }
    return [
      for (final f in folders)
        if (!p.isWithin(folder, f)) f,
      folder,
    ];
  }

  static String? _userMusicFolder() {
    final home =
        Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
    return home == null || home.isEmpty ? null : p.join(home, 'Music');
  }
}
