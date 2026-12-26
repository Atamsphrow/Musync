/// PC : quels modèles du karaoké sont là, et leur téléchargement.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/services/shared_http_client.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/model_store.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

sealed class ModelStatus {
  const ModelStatus();
}

class ModelMissing extends ModelStatus {
  const ModelMissing();
}

class ModelDownloading extends ModelStatus {
  const ModelDownloading(this.received, {this.isCut = false});

  /// In bytes, out of the model's size.
  final int received;

  /// The connection is down: the rest comes by itself once it is back.
  final bool isCut;
}

class ModelReady extends ModelStatus {
  const ModelReady();
}

class ModelFailed extends ModelStatus {
  const ModelFailed(this.message);

  /// For the user.
  final String message;
}

final modelStoreProvider = FutureProvider<ModelStore>((ref) async {
  final folder = await ref.watch(karaokeFolderProvider.future);
  return ModelStore(
    Directory(p.join(folder.path, 'modeles')),
    ref.watch(sharedHttpClientProvider),
  );
});

final karaokeModelsProvider =
    AsyncNotifierProvider<
      KaraokeModelsNotifier,
      Map<KaraokeModel, ModelStatus>
    >(KaraokeModelsNotifier.new);

class KaraokeModelsNotifier
    extends AsyncNotifier<Map<KaraokeModel, ModelStatus>> {
  /// Of the downloads under way, and of those that wait for their turn.
  final Map<KaraokeModel, Completer<void>> _cancels = {};

  /// Held by the one under way.
  final Lock _turn = Lock();

  @override
  Future<Map<KaraokeModel, ModelStatus>> build() async {
    ref.onDispose(() {
      for (final cancel in _cancels.values) {
        cancel.complete();
      }
      _cancels.clear();
    });
    final store = await ref.watch(modelStoreProvider.future);
    return {
      for (final model in KaraokeModel.values) model: _statusOf(store, model),
    };
  }

  static ModelStatus _statusOf(ModelStore store, KaraokeModel model) =>
      store.has(model) ? const ModelReady() : const ModelMissing();

  void _set(KaraokeModel model, ModelStatus status) =>
      state = AsyncData({...?state.valueOrNull, model: status});

  /// Downloads [model], from where it was left, once those asked for before
  /// it are there; its status says the rest.
  Future<void> download(KaraokeModel model) async {
    await future;
    if (_cancels.containsKey(model)) return;
    final cancel = _cancels[model] = Completer<void>();
    _set(model, const ModelDownloading(0));
    await _turn.synchronized(() => _download(model, cancel));
  }

  Future<void> _download(KaraokeModel model, Completer<void> cancel) async {
    if (cancel.isCompleted) return;
    final store = await ref.read(modelStoreProvider.future);
    // Shown to the tenth of a percent: thousands of pieces come in.
    final step = model.size ~/ 1000;
    var shown = 0;
    ModelStatus end = const ModelReady();
    try {
      await store.download(
        model,
        cancelled: cancel.future,
        onProgress: (received) {
          if (cancel.isCompleted) return;
          if (received - shown < step && received >= shown) return;
          shown = received;
          _set(model, ModelDownloading(received));
        },
        onCut: () {
          if (cancel.isCompleted) return;
          _set(model, ModelDownloading(shown, isCut: true));
        },
      );
    } on http.RequestAbortedException {
      return;
    } on Exception catch (error, stack) {
      DebugLog.instance.error(
        'Karaoké',
        'Modèle ${model.name} non téléchargé',
        error: error,
        stackTrace: stack,
      );
      end = ModelFailed(_messageOf(error));
    }
    // Cancelled while its last file was being checked.
    if (cancel.isCompleted) return;
    _cancels.remove(model);
    _set(model, end);
  }

  static String _messageOf(Exception error) => switch (error) {
    FileSystemException() =>
      'Le fichier n’a pas pu être écrit. Vérifiez la place qui reste sur le '
          'disque.',
    ModelDownloadException() =>
      'Le serveur n’a pas donné le fichier attendu. Réessayez plus tard.',
    _ =>
      'Le téléchargement s’est arrêté. Réessayez : il reprendra où il en '
          'était. Les détails sont dans le Journal.',
  };

  /// Stops the download; what is there is kept for the next one.
  void cancel(KaraokeModel model) {
    final cancel = _cancels.remove(model);
    if (cancel == null) return;
    cancel.complete();
    _set(model, const ModelMissing());
  }

  Future<void> delete(KaraokeModel model) async {
    final store = await ref.read(modelStoreProvider.future);
    try {
      await store.delete(model);
    } on FileSystemException catch (error) {
      DebugLog.instance.warning(
        'Karaoké',
        'Modèle ${model.name} non supprimé',
        error: error,
      );
    }
    _set(model, _statusOf(store, model));
  }

  /// [model] could not be opened: whether its files are all right. When they
  /// are not, they are deleted, and have to be downloaded again.
  Future<bool> verify(KaraokeModel model) async {
    final store = await ref.read(modelStoreProvider.future);
    final isRight = await store.verify(model);
    if (!isRight) _set(model, const ModelMissing());
    return isRight;
  }
}
