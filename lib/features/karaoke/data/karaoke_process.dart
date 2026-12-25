/// PC : le processus de calcul du karaoké, vu de Musync.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Starts a process that runs `runKaraokeWorker`: Musync itself, without a
/// window.
final karaokeProcessStarterProvider = Provider<Future<Process> Function()>(
  (ref) =>
      () => Process.start(Platform.resolvedExecutable, const [
        '--karaoke-worker',
      ]),
);

/// One job, in a process of its own.
class KaraokeProcess {
  KaraokeProcess._(this._process) {
    // Written to until it ends, which it may do on its own.
    _process.stdin.done.ignore();
    _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((text) => _errors = _lastPart(_errors + text));
  }

  /// Starts [job]. Its [events] have to be listened to at once.
  static Future<KaraokeProcess> start(
    Future<Process> Function() startProcess,
    WorkerJob job,
  ) async => KaraokeProcess._(await startProcess()).._write(job.encode());

  static const int _keptErrors = 2000;

  final Process _process;
  String _errors = '';

  static String _lastPart(String text) => text.length > _keptErrors
      ? text.substring(text.length - _keptErrors)
      : text;

  /// Up to [WorkFinished] or [WorkFailed], one of which always comes.
  late final Stream<WorkerEvent> events = _listen();

  Stream<WorkerEvent> _listen() async* {
    final lines = _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    await for (final line in lines) {
      final event = WorkerEvent.decode(line);
      if (event == null) continue;
      yield event;
      if (event is WorkFinished || event is WorkFailed) return;
    }
    final code = await _process.exitCode;
    yield WorkFailed(.other, 'The process ended (code $code). $_errors');
  }

  void follow(ListeningPosition position) => _write(position.encode());

  void _write(String line) => _process.stdin.writeln(line);

  /// Ends it at once, whatever it is doing. Its files are free after that.
  Future<void> stop() async {
    _process.kill();
    await _process.exitCode;
  }
}
