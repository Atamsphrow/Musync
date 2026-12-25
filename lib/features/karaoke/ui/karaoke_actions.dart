/// PC : « Sans la voix » et les paroles écrites à l'écoute, demandés d'où que
/// ce soit — avec, la première fois, ce qu'il faut télécharger.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_setup.dart';
import 'package:musync/features/library/data/models/song.dart';

/// Takes the voice away, or gives it back.
Future<void> toggleVoice(BuildContext context, WidgetRef ref) => _doOnceReady(
  context,
  ref,
  const VoiceRemoval(),
  (karaoke) => karaoke.toggle(),
);

/// Has the lyrics of [song] written, in [language] when the user chose it.
Future<void> writeLyrics(
  BuildContext context,
  WidgetRef ref,
  Song song, {
  String? language,
}) => _doOnceReady(
  context,
  ref,
  LyricsWriting(song, language: language),
  (karaoke) => karaoke.writeLyrics(song, language: language),
);

/// Tries again what went wrong for the song being played.
Future<void> retryKaraoke(
  BuildContext context,
  WidgetRef ref,
  KaraokeWish wish,
) => _doOnceReady(context, ref, wish, (karaoke) => karaoke.retry());

/// Does [action] when the models [wish] takes are there; offers to download
/// them otherwise.
Future<void> _doOnceReady(
  BuildContext context,
  WidgetRef ref,
  KaraokeWish wish,
  void Function(KaraokeNotifier karaoke) action,
) async {
  final Map<KaraokeModel, ModelStatus> models;
  try {
    models = await ref.read(karaokeModelsProvider.future);
  } on Exception catch (error, stack) {
    DebugLog.instance.error(
      'Karaoké',
      'Dossier du karaoké inaccessible',
      error: error,
      stackTrace: stack,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showOnly(
      const SnackBar(
        content: Text(
          'Le dossier du karaoké n’a pas pu être ouvert. Les détails sont '
          'dans le Journal.',
        ),
      ),
    );
    return;
  }
  if (!context.mounted) return;
  if (wish.hasModels((model) => models[model] is ModelReady)) {
    return action(ref.read(karaokeProvider.notifier));
  }
  await showKaraokeSetup(context, ref, wish);
}
