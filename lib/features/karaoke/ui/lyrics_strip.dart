/// PC : sous les paroles, ce que Musync peut écrire à l'écoute, où il en est,
/// et d'où viennent celles qu'il a écrites.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/desktop/ui/action_menu.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_actions.dart';
import 'package:musync/features/karaoke/ui/karaoke_setup.dart';
import 'package:musync/features/karaoke/ui/karaoke_texts.dart';
import 'package:musync/features/karaoke/ui/song_language.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/ui/embed_lyrics_action.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

/// Nothing at all for a song whose file has lyrics that follow the music.
class LyricsStrip extends ConsumerWidget {
  const LyricsStrip({super.key, this.withOrigin = true});

  /// Whether lyrics written by Musync are told apart: not where the strip
  /// would hide some of them.
  final bool withOrigin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final song = ref.watch(currentSongProvider);
    final shown = ref.watch(currentLyricsProvider).valueOrNull;
    final stage = ref.watch(karaokeProvider.select((it) => it.lyrics));
    final content = switch ((stage, shown?.synced)) {
      _ when song == null => null,
      (final LyricsFailed failure, _) => _Failure(failure, song: song),
      (final stage?, _) => _Progress(stage, song: song),
      // Still those of the song before.
      _ when shown == null || shown.song != song => null,
      (_, GeneratedLyrics()) when !withOrigin => null,
      (_, final GeneratedLyrics lyrics) => _Origin(lyrics, song: song),
      (_, final own?) when own.isNotEmpty => null,
      _ => _Offer(song: song, hasText: shown.unsynced?.isNotEmpty ?? false),
    };
    if (content == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, maxWidth: 640),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: content,
          ),
        ),
      ),
    );
  }
}

class _Text extends StatelessWidget {
  const _Text(this.text, {this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}

/// No lyrics that follow the music: Musync can see to it.
class _Offer extends ConsumerWidget {
  const _Offer({required this.song, required this.hasText});

  final Song song;
  final bool hasText;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    children: [
      Expanded(
        child: _Text(
          hasText
              ? 'Musync peut caler ce texte sur la voix, mot par mot.'
              : 'Musync peut écouter la voix et écrire les paroles.',
        ),
      ),
      const SizedBox(width: 8),
      FilledButton.tonal(
        onPressed: () => unawaited(writeLyrics(context, ref, song)),
        child: Text(hasText ? 'Caler' : 'Écrire'),
      ),
    ],
  );
}

class _Progress extends ConsumerWidget {
  const _Progress(this.stage, {required this.song});

  final LyricsStage stage;
  final Song song;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloaded = ref.watch(
      karaokeModelsProvider.select(
        (models) => downloadedOf(models.valueOrNull ?? const {}),
      ),
    );
    final (text, double? share) = switch (stage) {
      SeparatingVoice(:final share) => (
        'Étape 1 sur 2 : la voix est séparée de la musique',
        share,
      ),
      TryingOutCard() => (
        'Essai de la carte graphique, pour aller plus vite ensuite',
        null,
      ),
      ListeningToVoice(:final share) => (
        'Étape 2 sur 2 : Musync écoute la voix',
        share,
      ),
      AwaitingModel() || LyricsFailed() => (
        'Téléchargement du modèle${downloaded.isCut ? ' : connexion coupée, '
                  'la suite viendra toute seule' : ''}',
        downloaded.share,
      ),
    };
    return Row(
      children: [
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(child: _Text(text)),
                  if (share != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      percentOf(share),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: share == 0 ? null : share,
                borderRadius: BorderRadius.circular(2),
                semanticsLabel: text,
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
        _CloseButton('Arrêter', song: song),
      ],
    );
  }
}

class _Failure extends ConsumerWidget {
  const _Failure(this.failure, {required this.song});

  final LyricsFailed failure;
  final Song song;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Text(failure.reason, color: Theme.of(context).colorScheme.error),
            Wrap(
              children: switch (failure.cause) {
                .language => [
                  TextButton(
                    onPressed: () => unawaited(
                      openContentRoute(
                        ref,
                        AppRoutes.lyricsSearch,
                        args: SongRouteArgs(song: song),
                      ),
                    ),
                    child: const Text('Chercher les paroles'),
                  ),
                  TextButton(
                    onPressed: () => unawaited(_writeIn(context, ref, song)),
                    child: const Text('Choisir la langue'),
                  ),
                ],
                // It would hear nothing more.
                .silence => const [],
                _ => [
                  TextButton(
                    onPressed: () => unawaited(
                      retryKaraoke(context, ref, LyricsWriting(song)),
                    ),
                    child: const Text('Réessayer'),
                  ),
                ],
              },
            ),
          ],
        ),
      ),
      _CloseButton('Fermer', song: song),
    ],
  );
}

/// Has them written, or written again, in the language the user chooses.
Future<void> _writeIn(BuildContext context, WidgetRef ref, Song song) async {
  final language = await chooseSongLanguage(context);
  if (language == null || !context.mounted) return;
  await writeLyrics(context, ref, song, language: language.code);
}

class _CloseButton extends ConsumerWidget {
  const _CloseButton(this.tooltip, {required this.song});

  final String tooltip;
  final Song song;

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    iconSize: 20,
    icon: const Icon(Icons.close),
    tooltip: tooltip,
    onPressed: () => ref.read(karaokeProvider.notifier).cancelLyrics(song),
  );
}

/// Those that show are Musync's: how far to trust them, and what may become
/// of them.
class _Origin extends ConsumerWidget {
  const _Origin(this.lyrics, {required this.song});

  final GeneratedLyrics lyrics;
  final Song song;

  Future<void> _save(BuildContext context, WidgetRef ref) => embedLyrics(
    context,
    ref,
    filePath: song.filePath,
    synced: SyncedLyrics(lyrics.lines),
    successMessage: 'Paroles enregistrées dans le fichier.',
  );

  void _openMenu(BuildContext context, WidgetRef ref) => unawaited(
    showActionMenu(context, menuAnchor(context), [
      MenuAction(
        Icons.save_outlined,
        'Enregistrer dans le fichier',
        () => unawaited(_save(context, ref)),
      ),
      MenuAction(
        Icons.refresh,
        'Refaire…',
        () => unawaited(_writeIn(context, ref, song)),
      ),
      MenuAction(
        Icons.delete_outline,
        'Supprimer',
        () => unawaited(ref.read(karaokeProvider.notifier).removeLyrics(song)),
      ),
    ]),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    children: [
      Expanded(
        child: _Text(switch (lyrics.source) {
          .file => 'Texte du fichier, calé automatiquement',
          .heard => 'Paroles écrites à l’écoute : il peut y avoir des fautes',
          .heardInstead =>
            'Le texte du fichier n’est pas ce qui est chanté : celui-ci a '
                'été écrit à l’écoute',
        }),
      ),
      Builder(
        builder: (context) => IconButton(
          iconSize: 20,
          icon: const Icon(Icons.more_horiz),
          tooltip: 'Que faire de ces paroles',
          onPressed: () => _openMenu(context, ref),
        ),
      ),
    ],
  );
}
