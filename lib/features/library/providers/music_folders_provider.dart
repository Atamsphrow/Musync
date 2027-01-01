/// PC : les dossiers de musique, modifiables dans Paramètres › Bibliothèque.
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/library/data/desktop/library_watcher.dart';
import 'package:musync/features/library/data/desktop/music_folders_store.dart';
import 'package:musync/features/library/providers/library_provider.dart';

final musicFoldersStoreProvider = Provider<MusicFoldersStore>(
  (ref) => const MusicFoldersStore(),
);

final musicFoldersProvider =
    AsyncNotifierProvider<MusicFoldersNotifier, List<String>>(
      MusicFoldersNotifier.new,
    );

class MusicFoldersNotifier extends AsyncNotifier<List<String>> {
  @override
  Future<List<String>> build() => ref.read(musicFoldersStoreProvider).load();

  Future<void> add(String folder) async =>
      _commit(MusicFoldersStore.withFolder(await future, folder));

  Future<void> remove(String folder) async => _commit([
    for (final f in await future)
      if (f != folder) f,
  ]);

  /// Saved first, then shown and scanned: a failed save reaches the caller
  /// instead of a list that would be gone at the next launch.
  Future<void> _commit(List<String> folders) async {
    await ref.read(musicFoldersStoreProvider).save(folders);
    state = AsyncValue.data(List.unmodifiable(folders));
    ref.invalidate(songListProvider);
  }
}

/// Keeps the library in step with the folders while it is watched.
final libraryWatcherProvider = Provider<void>((ref) {
  final folders = ref.watch(musicFoldersProvider).valueOrNull;
  if (folders == null || folders.isEmpty) return;
  final watcher = LibraryWatcher(
    folders: folders,
    knownPaths: () => [
      for (final song in ref.read(songListProvider).valueOrNull ?? const [])
        song.filePath,
      for (final file in ref.read(ignoredFilesProvider)) file.path,
    ],
    onChange: () =>
        unawaited(ref.read(songListProvider.notifier).refreshQuietly()),
  );
  ref.onDispose(watcher.dispose);
});

/// Asks for a folder and adds it. False when the user gave up.
Future<bool> pickMusicFolder(WidgetRef ref) async {
  final notifier = ref.read(musicFoldersProvider.notifier);
  final folder = await FilePicker.getDirectoryPath(
    dialogTitle: 'Dossier de musique',
  );
  if (folder == null) return false;
  await notifier.add(folder);
  return true;
}
