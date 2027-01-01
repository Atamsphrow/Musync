/// PC : surveille les dossiers de musique, pour qu'un morceau ajouté ou
/// supprimé dans l'Explorateur le soit aussi dans la bibliothèque.
library;

import 'dart:async';
import 'dart:io';

import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/desktop/desktop_audio_query.dart';
import 'package:path/path.dart' as p;

class LibraryWatcher {
  LibraryWatcher({
    required List<String> folders,
    required this.knownPaths,
    required this.onChange,
    this.calm = const Duration(seconds: 3),
    this.retry = const Duration(minutes: 1),
    Stream<FileSystemEvent> Function(String folder)? watch,
  }) : _watch = watch ?? _watchFolder {
    for (final folder in folders) {
      _start(folder);
    }
  }

  /// Every audio file the library already knows of, shown or not.
  final Iterable<String> Function() knownPaths;

  /// Called once things have settled, if something really is different.
  final void Function() onChange;

  /// How long nothing must move before looking: an album being copied is one
  /// change, not twelve.
  final Duration calm;

  /// How often a folder that cannot be watched — an unplugged drive — is
  /// tried again.
  final Duration retry;

  /// A file being written without end must not put everything off for ever.
  static const int _maxPostponed = 10;

  final Stream<FileSystemEvent> Function(String folder) _watch;
  final Map<String, StreamSubscription<FileSystemEvent>> _watches = {};
  final Set<Timer> _retries = {};
  final Set<String> _touched = {};
  Timer? _settling;
  DateTime? _since;
  bool _closed = false;

  static Stream<FileSystemEvent> _watchFolder(String folder) =>
      Directory(folder).watch(recursive: true);

  void _start(String folder, {bool returned = false}) {
    if (_closed) return;
    // The watch does not always say that its folder is missing.
    if (!Directory(folder).existsSync()) return _startLater(folder);
    try {
      _watches[folder] = _watch(folder).listen(
        _onEvent,
        onError: (Object error) => _lost(folder, error),
        onDone: () => _lost(folder),
        cancelOnError: true,
      );
      if (returned) onChange();
    } on FileSystemException catch (error) {
      _lost(folder, error);
    }
  }

  void _lost(String folder, [Object? error]) {
    if (_closed) return;
    DebugLog.instance.warning(
      'Bibliothèque',
      'Dossier plus surveillé pour l’instant : $folder',
      error: error,
    );
    unawaited(_watches.remove(folder)?.cancel());
    _startLater(folder);
  }

  void _startLater(String folder) {
    late final Timer timer;
    timer = Timer(retry, () {
      _retries.remove(timer);
      _start(folder, returned: true);
    });
    _retries.add(timer);
  }

  void _onEvent(FileSystemEvent event) {
    final paths = [
      event.path,
      if (event is FileSystemMoveEvent) ?event.destination,
    ];
    // A folder is « modified » by whatever happens inside it, which is told
    // separately.
    final relevant = [
      for (final path in paths)
        if (event is! FileSystemModifyEvent ||
            _isAudio(path) ||
            _isLyrics(path))
          path,
    ];
    if (relevant.isEmpty) return;
    if (event is FileSystemModifyEvent) _rewritten.addAll(relevant);
    _touched.addAll(relevant);

    final now = DateTime.now();
    final since = _since ??= now;
    if (_settling != null && now.difference(since) > calm * _maxPostponed) {
      return;
    }
    _settling?.cancel();
    _settling = Timer(calm, () => unawaited(_look()));
  }

  /// Audio files whose content was changed from outside. Musync itself writes
  /// a new file and puts it in place, which does not count as one.
  final Set<String> _rewritten = {};

  Future<void> _look() async {
    final touched = Set.of(_touched);
    final rewritten = Set.of(_rewritten);
    _touched.clear();
    _rewritten.clear();
    _settling = null;
    _since = null;
    final known = {for (final path in knownPaths()) p.canonicalize(path)};
    for (final path in touched) {
      if (rewritten.contains(path) || await _differs(path, known)) {
        if (!_closed) onChange();
        return;
      }
    }
  }

  /// Whether the disk and the library disagree about [path].
  static Future<bool> _differs(String path, Set<String> known) async {
    // Beside which song, and saying what: the scan will tell.
    if (_isLyrics(path)) return true;
    final here = p.canonicalize(path);
    try {
      switch (await FileSystemEntity.type(path)) {
        case FileSystemEntityType.directory:
          // Moved in at once, a folder is announced without its content.
          await for (final file in Directory(
            path,
          ).list(recursive: true, followLinks: false)) {
            if (file is File &&
                _isAudio(file.path) &&
                !known.contains(p.canonicalize(file.path))) {
              return true;
            }
          }
          return false;
        case FileSystemEntityType.notFound:
          return known.any((k) => k == here || p.isWithin(here, k));
        default:
          return _isAudio(path) && !known.contains(here);
      }
    } on FileSystemException {
      return true; // The scan knows how to deal with it.
    }
  }

  /// Hidden files are not part of the library: see DesktopAudioQuery.
  static bool _isAudio(String path) =>
      !p.basename(path).startsWith('.') &&
      DesktopAudioQuery.extensions.contains(p.extension(path).toLowerCase());

  static bool _isLyrics(String path) =>
      p.extension(path).toLowerCase() == '.lrc';

  void dispose() {
    _closed = true;
    _settling?.cancel();
    for (final timer in _retries) {
      timer.cancel();
    }
    for (final watch in _watches.values) {
      unawaited(watch.cancel());
    }
  }
}
