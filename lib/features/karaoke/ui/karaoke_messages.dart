/// PC : ce que le karaoké dit en passant, quand rien d'autre à l'écran ne le
/// dit.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/karaoke/ui/karaoke_setup.dart';

/// To be called from a build: a voice that stays, and downloads that end.
void announceKaraoke(BuildContext context, WidgetRef ref) {
  void say(String text, {VoidCallback? onRetry}) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showOnly(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 8),
        action: onRetry == null
            ? null
            : SnackBarAction(label: 'Réessayer', onPressed: onRetry),
      ),
    );
  }

  ref
    ..listen(karaokeProvider.select((it) => it.failure), (_, failure) {
      if (failure == null) return;
      say(
        failure,
        onRetry: () =>
            unawaited(retryKaraoke(context, ref, const VoiceRemoval())),
      );
    })
    ..listen(karaokeModelsProvider, (before, after) {
      for (final model in KaraokeModel.values) {
        if (before?.valueOrNull?[model] is! ModelDownloading) continue;
        final status = after.valueOrNull?[model];
        // Once every provider has changed.
        scheduleMicrotask(() {
          if (!context.mounted || ref.read(karaokeSetupShownProvider)) return;
          if (status is ModelReady) {
            say(
              model == .voice
                  ? 'Le modèle qui sépare la voix est installé.'
                  : 'Le modèle qui écrit les paroles est installé.',
            );
          } else if (status case ModelFailed(:final message)) {
            say(
              message,
              onRetry: () => unawaited(
                ref.read(karaokeModelsProvider.notifier).download(model),
              ),
            );
          }
        });
      }
    });
}
