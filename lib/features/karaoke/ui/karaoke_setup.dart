/// PC : la première fois, ce que le karaoké doit télécharger.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_texts.dart';
import 'package:musync/features/karaoke/ui/model_progress.dart';
import 'package:musync/features/library/data/models/song.dart';

/// Whether [KaraokeSetup] shows: the downloads need no other message then.
final karaokeSetupShownProvider = StateProvider<bool>((ref) => false);

/// What the user asked for, to be done once the models it takes are there.
sealed class KaraokeWish {
  const KaraokeWish();

  /// Whether what it takes is among the models that [has] says.
  bool hasModels(bool Function(KaraokeModel model) has);
}

class VoiceRemoval extends KaraokeWish {
  const VoiceRemoval();

  @override
  bool hasModels(bool Function(KaraokeModel model) has) => has(.voice);
}

/// To take it away from the whole queue, ahead of time.
class QueuePreparing extends VoiceRemoval {
  const QueuePreparing();
}

class LyricsWriting extends KaraokeWish {
  const LyricsWriting(this.song, {this.language});

  final Song song;

  /// When the user chose it.
  final String? language;

  @override
  bool hasModels(bool Function(KaraokeModel model) has) =>
      has(.voice) && (has(.lightLyrics) || has(.preciseLyrics));
}

/// Offers to download what [wish] takes, or tells how far that has got. It
/// comes true once everything is there, even with this window closed.
Future<void> showKaraokeSetup(
  BuildContext context,
  WidgetRef ref,
  KaraokeWish wish,
) async {
  final shown = ref.read(karaokeSetupShownProvider.notifier);
  shown.state = true;
  await showDialog<void>(
    context: context,
    builder: (_) => KaraokeSetup(wish: wish),
  );
  shown.state = false;
}

class KaraokeSetup extends ConsumerStatefulWidget {
  const KaraokeSetup({super.key, required this.wish});

  final KaraokeWish wish;

  @override
  ConsumerState<KaraokeSetup> createState() => _KaraokeSetupState();
}

class _KaraokeSetupState extends ConsumerState<KaraokeSetup> {
  /// What the lyrics are to be written with; null for not at all.
  KaraokeModel? _lyrics = .lightLyrics;

  /// What the wait is for. Empty while there is still something to choose.
  List<KaraokeModel> _asked = const [];

  @override
  void initState() {
    super.initState();
    // Downloads asked for elsewhere may be all it takes.
    if (!widget.wish.hasModels(_isComing)) return;
    _asked = _underWay;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _makeWish();
    });
  }

  ModelStatus? _statusOf(KaraokeModel model) =>
      ref.read(karaokeModelsProvider).valueOrNull?[model];

  bool _isReady(KaraokeModel model) => _statusOf(model) is ModelReady;

  bool _isComing(KaraokeModel model) =>
      _isReady(model) || _statusOf(model) is ModelDownloading;

  bool get _hasLyrics => _isComing(.lightLyrics) || _isComing(.preciseLyrics);

  List<KaraokeModel> get _underWay => [
    for (final model in KaraokeModel.values)
      if (_statusOf(model) is ModelDownloading) model,
  ];

  List<KaraokeModel> get _chosen => [
    if (!_isComing(.voice)) .voice,
    if (!_hasLyrics) ?_lyrics,
  ];

  void _download(List<KaraokeModel> wanted) {
    final asked = {..._asked, ..._underWay, ...wanted};
    final models = ref.read(karaokeModelsProvider.notifier);
    for (final model in wanted) {
      unawaited(models.download(model));
    }
    _makeWish();
    setState(() => _asked = [...asked]);
  }

  /// The models may come at any time from now on.
  void _makeWish() {
    final karaoke = ref.read(karaokeProvider.notifier);
    switch (widget.wish) {
      case QueuePreparing():
        karaoke.prepareQueue();
      case VoiceRemoval():
        if (!ref.read(karaokeProvider).isOn) karaoke.toggle();
      case LyricsWriting(:final song, :final language):
        karaoke.writeLyrics(song, language: language);
    }
  }

  void _stop() {
    _asked.forEach(ref.read(karaokeModelsProvider.notifier).cancel);
    Navigator.of(context).pop();
  }

  void _onModels(AsyncValue<Map<KaraokeModel, ModelStatus>> models) {
    if (_asked.isEmpty || !_asked.every(_isReady)) return;
    // The last status may come in while this is closing already.
    if (ModalRoute.isCurrentOf(context) ?? false) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final models = ref.watch(karaokeModelsProvider).valueOrNull ?? const {};
    ref.listen(karaokeModelsProvider, (_, models) => _onModels(models));
    final isDownloading = _asked.any((it) => models[it] is ModelDownloading);
    // Once asked for, what is still missing did not come.
    final wanted = _asked.isEmpty
        ? _chosen
        : [..._asked.where((model) => !_isReady(model))];
    final size = wanted.fold(0, (sum, model) => sum + model.size);
    return AlertDialog(
      title: Text(switch (widget.wish) {
        VoiceRemoval() => 'Enlever la voix des morceaux',
        LyricsWriting() => 'Écrire les paroles à l’écoute',
      }),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: _asked.isEmpty
              ? _Choice(
                  wish: widget.wish,
                  needsVoice: !_isComing(.voice),
                  offersLyrics: !_hasLyrics,
                  lyrics: _lyrics,
                  onLyrics: (model) => setState(() => _lyrics = model),
                )
              : _Downloads(
                  statuses: {for (final model in _asked) model: ?models[model]},
                  isUnderWay: isDownloading,
                ),
        ),
      ),
      actions: [
        if (isDownloading) ...[
          TextButton(onPressed: _stop, child: const Text('Arrêter')),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Continuer à écouter'),
          ),
        ] else ...[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(_asked.isEmpty ? 'Pas maintenant' : 'Fermer'),
          ),
          FilledButton(
            onPressed: wanted.isEmpty ? null : () => _download(wanted),
            child: Text(
              _asked.isEmpty ? 'Télécharger (${roomOf(size)})' : 'Réessayer',
            ),
          ),
        ],
      ],
    );
  }
}

/// What it does, and with which model to write the lyrics.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.wish,
    required this.needsVoice,
    required this.offersLyrics,
    required this.lyrics,
    required this.onLyrics,
  });

  final KaraokeWish wish;
  final bool needsVoice;
  final bool offersLyrics;
  final KaraokeModel? lyrics;
  final ValueChanged<KaraokeModel?> onLyrics;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(switch (wish) {
          VoiceRemoval() =>
            'Musync sépare la voix de la musique, puis joue l’instrumental à '
                'la place du morceau. Vos fichiers ne changent pas.',
          LyricsWriting() =>
            'Musync isole la voix et l’écoute pour écrire les paroles, ou '
                'pour caler mot par mot le texte que le fichier contient '
                'déjà.',
        }),
        const SizedBox(height: 12),
        Text(
          'Tout se fait sur cet ordinateur : rien n’est envoyé. '
          '${needsVoice ? 'Le modèle qui sépare la voix pèse '
                    '${roomOf(KaraokeModel.voice.size)}, à télécharger une '
                    'seule fois.' : ''}',
        ),
        if (offersLyrics) ...[
          const SizedBox(height: 20),
          Text(switch (wish) {
            VoiceRemoval() => 'Pour les morceaux sans paroles synchronisées',
            LyricsWriting() => 'Avec quel modèle ?',
          }, style: textTheme.titleSmall),
          const SizedBox(height: 4),
          RadioGroup<KaraokeModel?>(
            groupValue: lyrics,
            onChanged: onLyrics,
            child: Column(
              children: [
                _option(
                  .lightLyrics,
                  'Les écrire vite',
                  '${roomOf(KaraokeModel.lightLyrics.size)}. Suffit pour '
                      'caler un texte ; fait des fautes quand il l’écrit.',
                ),
                _option(
                  .preciseLyrics,
                  'Les écrire avec moins de fautes',
                  '${roomOf(KaraokeModel.preciseLyrics.size)}. Deux à trois '
                      'fois plus long, et 2,5 Go de mémoire.',
                ),
                if (wish is VoiceRemoval)
                  _option(
                    null,
                    'Ne pas les écrire',
                    'À ajouter quand vous voulez, dans Paramètres › Lecture.',
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  static Widget _option(KaraokeModel? model, String title, String hint) =>
      RadioListTile<KaraokeModel?>(
        value: model,
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(hint),
      );
}

/// How far each download has got.
class _Downloads extends StatelessWidget {
  const _Downloads({required this.statuses, required this.isUnderWay});

  final Map<KaraokeModel, ModelStatus> statuses;
  final bool isUnderWay;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final MapEntry(key: model, value: status) in statuses.entries) ...[
          Text(titleOfModel(model), style: textTheme.titleSmall),
          const SizedBox(height: 6),
          ModelProgress(model: model, status: status),
          const SizedBox(height: 16),
        ],
        if (isUnderWay)
          const Text(
            'La suite se fera toute seule, même avec cette fenêtre fermée.',
          ),
      ],
    );
  }
}
