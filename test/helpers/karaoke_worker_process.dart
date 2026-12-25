/// PC : le processus de calcul du karaoké, lancé pour de vrai par les tests.
library;

import 'dart:io';

import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:path/path.dart' as p;

/// A worker over the plain Dart of the Flutter SDK, as Musync would start
/// itself; or the real musync.exe, when MUSYNC_EXE says where it is.
Future<Process> startKaraokeWorker() {
  final app = Platform.environment['MUSYNC_EXE'];
  if (app != null) {
    return Process.start(app, const [
      '--karaoke-worker',
    ], environment: workerEnvironment);
  }
  final flutter = Platform.environment['FLUTTER_ROOT']!;
  return Process.start(
    p.join(flutter, 'bin', 'cache', 'dart-sdk', 'bin', 'dart'),
    [
      '--packages=${p.absolute('.dart_tool', 'package_config.json')}',
      p.absolute('test', 'helpers', 'karaoke_worker_main.dart'),
    ],
    environment: workerEnvironment,
  );
}
