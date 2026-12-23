/// PC : les morceaux ouverts depuis l'Explorateur — double-clic, « Ouvrir
/// avec » — ou déposés sur la fenêtre. Ils jouent aussitôt, qu'ils soient ou
/// non dans la bibliothèque.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/library/data/desktop/desktop_audio_query.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:on_audio_query_platform_interface/on_audio_query_platform_interface.dart';
import 'package:path/path.dart' as p;

/// Reads the songs behind paths, folders included, in the order given.
typedef FileReader = Future<List<Song>> Function(List<String> paths);

final fileReaderProvider = Provider<FileReader>(
  (ref) => (paths) async {
    final query = OnAudioQueryPlatform.instance;
    if (query is! DesktopAudioQuery) return const [];
    final found = await query.describe(paths);
    return found.map(MusicScanner.songFrom).toList();
  },
);

/// True while files are held over the window, not dropped yet.
final filesHoverProvider = StateProvider<bool>((ref) => false);

final openedFilesProvider = Provider<void>((ref) {
  final window = ref.watch(desktopWindowProvider);
  if (!window.isAvailable) return;
  final opener = _FileOpener(ref);
  final events = window.events.listen((event) {
    if (event.name == 'filesHover') {
      ref.read(filesHoverProvider.notifier).state = event.value == true;
    } else if (event.name == 'openFiles' && event.value is List) {
      opener.add((event.value! as List).whereType<String>());
    }
  });
  ref.onDispose(() {
    unawaited(events.cancel());
    opener.dispose();
  });
  unawaited(window.takeFiles().then(opener.add));
});

class _FileOpener {
  _FileOpener(this._ref);

  /// Explorer starts one Musync per selected file: they arrive one after the
  /// other, and make a single queue.
  static const Duration _gathering = Duration(milliseconds: 400);

  final Ref _ref;
  final List<String> _paths = [];
  Timer? _timer;

  void add(Iterable<String> paths) {
    if (paths.isEmpty) return;
    _paths.addAll(paths);
    _timer?.cancel();
    _timer = Timer(_gathering, () => unawaited(_play()));
  }

  void dispose() => _timer?.cancel();

  Future<void> _play() async {
    final paths = List.of(_paths);
    _paths.clear();
    try {
      final songs = _asInLibrary(await _ref.read(fileReaderProvider)(paths));
      if (songs.isEmpty) {
        _say('Aucun morceau que Musync sache lire dans ce qui a été ouvert.');
        return;
      }
      unawaited(
        _ref
            .read(namedQueuesProvider.notifier)
            .remember('Fichiers ouverts', songs),
      );
      await _ref
          .read(audioPlayerServiceProvider)
          .playSong(songs.first, queue: songs, index: 0);
    } catch (error, stack) {
      DebugLog.instance.error(
        'Player',
        'Fichiers ouverts depuis l’Explorateur : lecture impossible',
        error: error,
        stackTrace: stack,
      );
      _say('Ce fichier n’a pas pu être lu.');
    }
  }

  /// The library's own song for a file it has: Explorer may write the same
  /// path in another case, and it would pass for another track.
  List<Song> _asInLibrary(List<Song> songs) {
    final library = {
      for (final song in _ref.read(songListProvider).valueOrNull ?? <Song>[])
        p.canonicalize(song.filePath): song,
    };
    return [
      for (final song in songs) library[p.canonicalize(song.filePath)] ?? song,
    ];
  }

  void _say(String text) =>
      appMessengerKey.currentState?.showOnly(SnackBar(content: Text(text)));
}
