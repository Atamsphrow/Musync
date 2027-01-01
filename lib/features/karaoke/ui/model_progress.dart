/// PC : où en est le téléchargement d'un modèle du karaoké.
library;

import 'package:flutter/material.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_texts.dart';

class ModelProgress extends StatelessWidget {
  const ModelProgress({super.key, required this.model, required this.status});

  final KaraokeModel model;
  final ModelStatus status;

  @override
  Widget build(BuildContext context) {
    // Otherwise as the text around it: a row of the settings, or a dialog.
    const style = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
    final size = roomOf(model.size);
    return switch (status) {
      ModelMissing() => Text(size, style: style),
      ModelReady() => Text('Installé · $size', style: style),
      ModelFailed(:final message) => Text(
        message,
        style: style.copyWith(color: Theme.of(context).colorScheme.error),
      ),
      ModelDownloading(received: 0, isCut: false) => Text(
        'En attente · $size',
        style: style,
      ),
      ModelDownloading(:final received, :final isCut) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(
            value: received / model.size,
            borderRadius: BorderRadius.circular(2),
            semanticsLabel: titleOfModel(model),
          ),
          const SizedBox(height: 6),
          Text(
            '${percentOf(received / model.size)} de $size'
            '${isCut ? '. Connexion coupée : la suite viendra toute seule '
                      'dès son retour.' : ''}',
            style: style,
          ),
        ],
      ),
    };
  }
}
