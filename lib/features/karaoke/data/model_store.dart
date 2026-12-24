/// PC : télécharge les modèles du karaoké, les contrôle et les range.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:path/path.dart' as p;

/// The server did not give what was asked for.
class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);

  final String message;

  @override
  String toString() => 'ModelDownloadException: $message';
}

class ModelStore {
  const ModelStore(
    this.folder,
    this._client, {
    this.stall = const Duration(seconds: 30),
    this.pause = const Duration(seconds: 3),
  });

  final Directory folder;
  final http.Client _client;

  /// How long without a byte before asking again.
  final Duration stall;

  /// Between two tries.
  final Duration pause;

  /// How many times in a row the connection may fail without bringing
  /// anything.
  static const int _tries = 4;

  Directory _folderOf(KaraokeModel model) =>
      Directory(p.join(folder.path, model.name));

  String pathOf(KaraokeModel model, ModelFile file) =>
      p.join(_folderOf(model).path, file.name);

  bool has(KaraokeModel model) =>
      model.files.every((file) => _hasWhole(File(pathOf(model, file)), file));

  // Nothing gets this name before its contents have been checked.
  static bool _hasWhole(File file, ModelFile model) =>
      file.existsSync() && file.lengthSync() == model.size;

  static File _partOf(File file) => File('${file.path}.part');

  /// Downloads what is missing of [model], from where it was left. Says how
  /// many bytes are there each time some come in; stops when [cancelled]
  /// completes, keeping them.
  Future<void> download(
    KaraokeModel model, {
    required void Function(int received) onProgress,
    required Future<void> cancelled,
  }) async {
    await _folderOf(model).create(recursive: true);
    var before = 0;
    for (final file in model.files) {
      final target = File(pathOf(model, file));
      if (!_hasWhole(target, file)) {
        await _fetch(
          file,
          _partOf(target),
          (received) => onProgress(before + received),
          cancelled,
        );
        await _check(file, _partOf(target));
        await _partOf(target).rename(target.path);
      }
      before += file.size;
      onProgress(before);
    }
  }

  Future<void> _fetch(
    ModelFile model,
    File part,
    void Function(int received) onProgress,
    Future<void> cancelled,
  ) async {
    var failures = 0;
    while (true) {
      final start = await part.exists() ? await part.length() : 0;
      if (start == model.size) return;
      onProgress(start);
      try {
        await _fetchFrom(start, model, part, onProgress, cancelled);
        continue;
      } on FileSystemException {
        // The disk is full, or cannot be written to: asking again is no help.
        rethrow;
      } on Exception catch (error) {
        if (error is http.RequestAbortedException) rethrow;
        final received = await part.exists() ? await part.length() : 0;
        failures = received > start ? 1 : failures + 1;
        DebugLog.instance.warning(
          'Karaoké',
          '${model.url} interrompu à $received octets',
          error: error,
        );
        if (failures == _tries) rethrow;
      }
      await Future.any([Future<void>.delayed(pause), cancelled]);
    }
  }

  Future<void> _fetchFrom(
    int start,
    ModelFile model,
    File part,
    void Function(int received) onProgress,
    Future<void> cancelled,
  ) async {
    final request = http.AbortableRequest(
      'GET',
      Uri.parse(model.url),
      abortTrigger: cancelled,
    );
    // As it is on the server: its size and its hash are known.
    request.headers['Accept-Encoding'] = 'identity';
    if (start > 0) request.headers['Range'] = 'bytes=$start-';
    final response = await _client.send(request).timeout(stall);
    // 200: the whole file again; 206: what was missing.
    final isRest = response.statusCode == HttpStatus.partialContent;
    if (!isRest && response.statusCode != HttpStatus.ok) {
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        await part.delete();
      }
      throw ModelDownloadException('code ${response.statusCode}');
    }
    var received = isRest ? start : 0;
    final file = await part.open(
      mode: isRest ? FileMode.writeOnlyAppend : FileMode.writeOnly,
    );
    try {
      await for (final bytes in response.stream.timeout(stall)) {
        await file.writeFrom(bytes);
        received += bytes.length;
        onProgress(received);
      }
    } finally {
      await file.close();
    }
    if (received > model.size) {
      await part.delete();
      throw const ModelDownloadException('not the file expected');
    }
  }

  static Future<void> _check(ModelFile model, File part) async {
    if (await _hashOf(part.path) == model.sha256) return;
    await part.delete();
    throw const ModelDownloadException('not the file expected');
  }

  static Future<String> _hashOf(String path) => Isolate.run(
    () async => '${await sha256.bind(File(path).openRead()).first}',
  );

  /// Reads [model] again to the end: deletes what is damaged, and says
  /// whether it was all right.
  Future<bool> verify(KaraokeModel model) async {
    var isRight = true;
    for (final file in model.files) {
      final target = File(pathOf(model, file));
      if (_hasWhole(target, file) &&
          await _hashOf(target.path) == file.sha256) {
        continue;
      }
      isRight = false;
      if (await target.exists()) await target.delete();
    }
    return isRight;
  }

  Future<void> delete(KaraokeModel model) async {
    final files = _folderOf(model);
    if (await files.exists()) await files.delete(recursive: true);
  }
}
