/// Settings › Lecture, sur PC : les modèles du karaoké, la carte graphique, et
/// la place que prennent les instrumentaux.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/graphics_card.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_texts.dart';
import 'package:musync/features/karaoke/ui/model_progress.dart';

class KaraokeSettings extends ConsumerWidget {
  const KaraokeSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final models = ref.watch(karaokeModelsProvider).valueOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Karaoké', style: textTheme.titleSmall),
              const SizedBox(height: 2),
              Text(
                'Le bouton « Karaoké » (touche K) joue l’instrumental à la '
                'place du morceau, et prépare toute la suite de la file '
                'pendant ce temps. S’il n’y a pas de paroles synchronisées, '
                'Musync peut aussi les écrire en écoutant la voix. Tout se '
                'fait sur cet ordinateur.',
                style: textTheme.bodySmall,
              ),
            ],
          ),
        ),
        if (models != null)
          for (final MapEntry(key: model, value: status) in models.entries)
            _ModelTile(model: model, status: status),
        const _CardTile(),
        const _InstrumentalsTile(),
      ],
    );
  }
}

class _ModelTile extends ConsumerWidget {
  const _ModelTile({required this.model, required this.status});

  final KaraokeModel model;
  final ModelStatus status;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final models = ref.read(karaokeModelsProvider.notifier);
    final isSure = await _confirm(
      context,
      title: 'Supprimer ce modèle ?',
      text:
          '${titleOfModel(model)} : il faudra télécharger '
          '${roomOf(model.size)} pour s’en servir à nouveau.',
      action: 'Supprimer',
    );
    if (isSure) await models.delete(model);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final models = ref.read(karaokeModelsProvider.notifier);
    return ListTile(
      leading: Icon(
        model == .voice ? Icons.voice_over_off_outlined : Icons.hearing,
      ),
      title: Text(titleOfModel(model)),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: ModelProgress(model: model, status: status),
      ),
      trailing: switch (status) {
        ModelMissing() => TextButton(
          onPressed: () => unawaited(models.download(model)),
          child: const Text('Télécharger'),
        ),
        ModelFailed() => TextButton(
          onPressed: () => unawaited(models.download(model)),
          child: const Text('Réessayer'),
        ),
        ModelDownloading() => TextButton(
          onPressed: () => models.cancel(model),
          child: const Text('Arrêter'),
        ),
        ModelReady() => TextButton(
          onPressed: () => unawaited(_delete(context, ref)),
          child: const Text('Supprimer'),
        ),
      },
    );
  }
}

class _CardTile extends ConsumerWidget {
  const _CardTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final card = ref.watch(graphicsCardProvider).valueOrNull;
    if (card == null || card.module == null) return const SizedBox.shrink();
    return SwitchListTile(
      secondary: const Icon(Icons.memory),
      title: const Text('Carte graphique'),
      subtitle: Text(newsOfCard(card)),
      value: card.isWanted,
      onChanged: (isWanted) =>
          unawaited(ref.read(graphicsCardProvider.notifier).want(isWanted)),
    );
  }
}

/// How much room the instrumentals take, in bytes, and how much they may.
final _instrumentalsRoomProvider =
    FutureProvider.autoDispose<({int size, int limit})>((ref) async {
      final cache = await ref.watch(instrumentalCacheProvider.future);
      return (size: cache.size, limit: cache.limit);
    });

class _InstrumentalsTile extends ConsumerWidget {
  const _InstrumentalsTile();

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final karaoke = ref.read(karaokeProvider.notifier);
    final isSure = await _confirm(
      context,
      title: 'Supprimer les instrumentaux ?',
      text:
          'Musync les refera quand vous écouterez ces morceaux en karaoké. '
          'Vos fichiers et les paroles ne changent pas.',
      action: 'Supprimer',
    );
    if (!isSure) return;
    await karaoke.clearInstrumentals();
    if (context.mounted) ref.invalidate(_instrumentalsRoomProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final room = ref.watch(_instrumentalsRoomProvider).valueOrNull;
    if (room == null) return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.library_music_outlined),
      title: const Text('Instrumentaux déjà faits'),
      subtitle: Text(
        room.size == 0
            ? 'Aucun pour l’instant'
            : '${roomOf(room.size)} sur ${roomOf(room.limit)} au plus : les '
                  'moins écoutés s’effacent d’eux-mêmes.',
      ),
      trailing: room.size == 0
          ? null
          : TextButton(
              onPressed: () => unawaited(_clear(context, ref)),
              child: const Text('Vider'),
            ),
    );
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
