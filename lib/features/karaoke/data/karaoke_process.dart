/// PC : le processus de calcul du karaoké, vu de Musync.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:path/path.dart' as p;

/// The libraries the calculations are made with, by their full paths.
/// [graphicsCard] is ONNX Runtime's own, for graphics cards.
typedef KaraokeLibraries = ({
  String onnxRuntime,
  String graphicsCard,
  String libmpv,
});

/// Beside Musync's own program. The variables are for the trials on Linux.
final karaokeLibrariesProvider = Provider<KaraokeLibraries>((ref) {
  final folder = p.dirname(Platform.resolvedExecutable);
  String find(String variable, String name) =>
      Platform.environment[variable] ?? p.join(folder, name);
  return (
    onnxRuntime: find('MUSYNC_ORT', 'onnxruntime.dll'),
    graphicsCard: find('MUSYNC_WEBGPU', 'onnxruntime_providers_webgpu.dll'),
    libmpv: find('MUSYNC_LIBMPV', 'libmpv-2.dll'),
  );
});

/// Starts a process that runs `runKaraokeWorker`: Musync itself, without a
/// window.
final karaokeProcessStarterProvider = Provider<Future<Process> Function()>(
  (ref) =>
      () => startWorkerOf(Platform.resolvedExecutable),
);

/// [musync]: its program. It is told which process to end with.
Future<Process> startWorkerOf(String musync) => Process.start(musync, [
  '--karaoke-worker',
  '$pid',
], environment: workerEnvironment);

/// Without this, ONNX Runtime's library for graphics cards gives this computer
/// a number, and tells Microsoft about its use.
const Map<String, String> workerEnvironment = {'ORT_DISABLE_TELEMETRY': '1'};

/// One job, in a process of its own.
class KaraokeProcess {
  KaraokeProcess._(this._process, this._patience) {
    // Written to until it ends, which it may do on its own.
    _process.stdin.done.ignore();
    _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((text) => _errors = _lastPart(_errors + text));
  }

  /// Starts [job]. Its [events] have to be listened to at once.
  ///
  /// With a graphics card, it is given up when it says nothing for as long as
  /// [patience]: some cards leave the library that uses them waiting forever.
  static Future<KaraokeProcess> start(
    Future<Process> Function() startProcess,
    WorkerJob job, {
    @visibleForTesting Duration patience = const Duration(minutes: 2),
  }) async =>
      KaraokeProcess._(await startProcess(), job.card == null ? null : patience)
        .._write(job.encode());

  static const int _keptErrors = 2000;

  final Process _process;
  final Duration? _patience;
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
    var isStuck = false;
    final watch = _watch(() {
      isStuck = true;
      _process.kill();
    });
    try {
      await for (final line in lines) {
        watch?.reset();
        final event = WorkerEvent.decode(line);
        if (event == null) continue;
        yield event;
        if (event is WorkFinished || event is WorkFailed) return;
      }
    } finally {
      watch?.cancel();
    }
    final code = await _process.exitCode;
    yield isStuck
        ? WorkFailed(.stuck, 'No answer for $_patience. $_errors')
        : WorkFailed(.other, 'The process ended (code $code). $_errors');
  }

  _Watch? _watch(void Function() onSilence) => switch (_patience) {
    null => null,
    final patience => _Watch(patience, onSilence),
  };

  void follow(ListeningPosition position) => _write(position.encode());

  void _write(String line) => _process.stdin.writeln(line);

  /// Ends it at once, whatever it is doing. Its files are free after that.
  Future<void> stop() async {
    _process.kill();
    await _process.exitCode;
  }
}

/// Calls [_onSilence] once nothing was heard for long.
class _Watch {
  _Watch(Duration patience, this._onSilence) {
    _clock = Timer.periodic(patience ~/ _steps, (_) {
      if (++_silent == _steps) _onSilence();
    });
  }

  /// Counted in steps, and not all at once: nobody has been waiting while the
  /// computer was asleep.
  static const int _steps = 12;

  final void Function() _onSilence;
  late final Timer _clock;
  int _silent = 0;

  void reset() => _silent = 0;
  void cancel() => _clock.cancel();
}
