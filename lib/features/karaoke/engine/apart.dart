/// PC : un réseau gardé dans un isolat à lui, pour que le reste du travail
/// n'attende pas après lui.
library;

import 'dart:async';
import 'dart:isolate';

/// Who wants to know what comes of doing something with a [T].
typedef _Call<T> = (SendPort answer, FutureOr<Object?> Function(T) action);

/// Something heavy that is made and used in an isolate of its own: what it
/// takes seconds for holds up nobody else.
class Apart<T> {
  Apart._(this._isolate, this._calls);

  /// Completes once [make] is done, with its error if it has one.
  static Future<Apart<T>> open<T>(T Function() make) async {
    final answer = ReceivePort();
    final isolate = await Isolate.spawn(_serve<T>, (answer.sendPort, make));
    return Apart._(isolate, await _resultOf<SendPort>(answer));
  }

  final Isolate _isolate;
  final SendPort _calls;

  /// What [action] makes of it, one call after the other. All that [action]
  /// refers to is copied there and back.
  Future<R> use<R>(FutureOr<R> Function(T it) action) {
    final answer = ReceivePort();
    _calls.send((answer.sendPort, action));
    return _resultOf<R>(answer);
  }

  /// To be done with it, once nothing is asked of it any more.
  void close() => _isolate.kill();

  static Future<R> _resultOf<R>(ReceivePort answer) async =>
      switch (await answer.first) {
        (final Object error, final StackTrace stack) =>
          Error.throwWithStackTrace(error, stack),
        [final R result] => result,
        final other => throw StateError('Not an answer: $other'),
      };

  static Future<void> _serve<T>((SendPort, T Function()) start) async {
    final (answer, make) = start;
    final calls = ReceivePort();
    final T it;
    try {
      it = make();
      answer.send([calls.sendPort]);
    } on Object catch (error, stack) {
      calls.close();
      return _fail(answer, error, stack);
    }
    await for (final call in calls.cast<_Call<T>>()) {
      final (answer, action) = call;
      try {
        answer.send([await action(it)]);
      } on Object catch (error, stack) {
        _fail(answer, error, stack);
      }
    }
  }

  static void _fail(SendPort answer, Object error, StackTrace stack) {
    try {
      answer.send((error, stack));
    } on ArgumentError {
      // It holds something that cannot leave this isolate.
      answer.send((RemoteError('$error', '$stack'), stack));
    }
  }
}
