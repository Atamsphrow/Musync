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

sealed class ModelStatus {
  const ModelStatus();
}

class ModelMissing extends ModelStatus {
  const ModelMissing();
}

class ModelDownloading extends ModelStatus {
  const ModelDownloading(this.received);

  /// In bytes, out of the model's size.
  final int received;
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
  final Map<KaraokeModel, Completer<void>> _cancels = {};

  @override
  Future<Map<KaraokeModel, ModelStatus>> build() async {
    ref.onDispose(() => KaraokeModel.values.forEach(cancel));
    final store = await ref.watch(modelStoreProvider.future);
    return {
      for (final model in KaraokeModel.values) model: _statusOf(store, model),
    };
  }

  static ModelStatus _statusOf(ModelStore store, KaraokeModel model) =>
      store.has(model) ? const ModelReady() : const ModelMissing();

  void _set(KaraokeModel model, ModelStatus status) =>
      state = AsyncData({...?state.valueOrNull, model: status});

  /// Downloads [model], from where it was left; its status says the rest.
  Future<void> download(KaraokeModel model) async {
    await future;
    if (_cancels.containsKey(model)) return;
    final cancel = _cancels[model] = Completer<void>();
    final store = await ref.read(modelStoreProvider.future);
    // Shown to the tenth of a percent: thousands of pieces come in.
    final step = model.size ~/ 1000;
    var shown = 0;
    _set(model, const ModelDownloading(0));
    try {
      await store.download(
        model,
        cancelled: cancel.future,
        onProgress: (received) {
          if (received - shown < step && received >= shown) return;
          shown = received;
          _set(model, ModelDownloading(received));
        },
      );
      _set(model, const ModelReady());
    } on http.RequestAbortedException {
      _set(model, const ModelMissing());
    } on Exception catch (error, stack) {
      DebugLog.instance.error(
        'Karaoké',
        'Modèle ${model.name} non téléchargé',
        error: error,
        stackTrace: stack,
      );
      _set(model, ModelFailed(_messageOf(error)));
    } finally {
      _cancels.remove(model);
    }
  }

  static String _messageOf(Exception error) => switch (error) {
    FileSystemException() =>
      'Le fichier n’a pas pu être écrit. Vérifiez la place qui reste sur le '
          'disque.',
    ModelDownloadException() =>
      'Le serveur n’a pas donné le fichier attendu. Réessayez plus tard.',
    _ =>
      'La connexion a été coupée. Réessayez : le téléchargement reprendra où '
          'il en était.',
  };

  /// Stops the download; what is there is kept for the next one.
  void cancel(KaraokeModel model) => _cancels.remove(model)?.complete();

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
