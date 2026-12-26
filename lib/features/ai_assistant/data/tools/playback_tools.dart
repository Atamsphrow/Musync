/// Outils de lecture : jouer, pause, suivant, précédent, aléatoire, répétition.
///
/// Branchés sur [AudioPlayerService], les mêmes méthodes que les boutons de
/// l'app appellent — l'assistant ne fait rien que l'UI ne sache déjà faire.
library;

import 'dart:async';

import 'package:just_audio/just_audio.dart';
import 'package:musync/features/ai_assistant/data/ai_tool.dart';
import 'package:musync/features/player/data/volume_fade.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

class PlayTool extends AiTool {
  const PlayTool();

  @override
  String get name => 'play';

  @override
  String get description =>
      'Lance ou reprend la lecture. Avec "query", cherche le morceau dans la '
      'bibliothèque et le joue (premier résultat, la file devient les '
      'résultats) ; sans titre ni artiste correspondant, "query" est cherché '
      'dans les paroles (« la chanson qui dit … » : passe le vers). Sans '
      '"query", reprend simplement la lecture en cours.';

  @override
  Map<String, Object?> get parametersSchema => {
        'type': 'object',
        'properties': {
          'query':
              'string, optionnel — titre ou artiste à chercher et jouer',
          'fadeIn':
              'booléen, optionnel — fondu d’ouverture (posé par les alarmes '
              'via AutomationRunner, pas par le modèle)',
        },
      };

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final q = optString(args, 'query');
    return q == null ? 'Reprendre la lecture.' : 'Jouer « $q ».';
  }

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final service = ctx.ref.read(audioPlayerServiceProvider);
    final q = optString(args, 'query');
    // Posé par AutomationRunner.runFired : les alarmes démarrent
    // toujours en fondu (réveil en douceur) — intégré, sans réglage.
    // Validé comme les autres arguments : une valeur non booléenne lève
    // au lieu d'être silencieusement ignorée.
    final fadeIn =
        optBool(args, 'fadeIn') ? VolumeFade.alarmDuration : null;
    if (q == null) {
      if (service.currentSong == null) {
        return AiToolResult.fail('Rien en cours de lecture.');
      }
      await awaitPlaybackStart(service.play(fadeIn: fadeIn));
      return AiToolResult.ok('Lecture reprise.');
    }
    final songs = await librarySongs(ctx.ref);
    var matches = matchSongs(songs, verseQuery(q));
    String? verse;
    if (matches.isEmpty) {
      // Rien par le titre ou l'artiste : peut-être un vers dont on se
      // souvient — la même recherche que la barre de la bibliothèque.
      final byLyrics = await lyricsMatches(ctx.ref, songs, q);
      matches = byLyrics.keys.toList();
      if (matches.isNotEmpty) verse = byLyrics[matches.first];
    }
    if (matches.isEmpty) {
      return AiToolResult.fail('Aucun morceau trouvé pour « $q ».');
    }
    final first = matches.first;
    // Kept among the queues under what was asked for.
    unawaited(
      ctx.ref.read(namedQueuesProvider.notifier).remember(q, matches),
    );
    await awaitPlaybackStart(
      service.playSong(first, queue: matches, index: 0, fadeIn: fadeIn),
    );
    return AiToolResult.ok(
      verse == null || verse.isEmpty
          ? 'Lecture de ${songLabel(first)}.'
          : 'Lecture de ${songLabel(first)} (paroles : « $verse »).',
    );
  }
}

class PauseTool extends AiTool {
  const PauseTool();

  @override
  String get name => 'pause';

  @override
  String get description => 'Met la lecture en pause.';

  @override
  Map<String, Object?> get parametersSchema =>
      {'type': 'object', 'properties': const {}};

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Mettre en pause.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    await ctx.ref.read(audioPlayerServiceProvider).pause();
    return AiToolResult.ok('En pause.');
  }
}

class NextTool extends AiTool {
  const NextTool();

  @override
  String get name => 'next';

  @override
  String get description => 'Passe au morceau suivant dans la file.';

  @override
  Map<String, Object?> get parametersSchema =>
      {'type': 'object', 'properties': const {}};

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Passer au morceau suivant.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final service = ctx.ref.read(audioPlayerServiceProvider);
    if (service.queue.length < 2) {
      return AiToolResult.fail('Un seul morceau dans la file.');
    }
    final before = service.currentSong;
    await service.next();
    final now = service.currentSong;
    if (now == null || now == before) return AiToolResult.ok('Morceau suivant.');
    return AiToolResult.ok('${songLabel(now)}.');
  }
}

class PreviousTool extends AiTool {
  const PreviousTool();

  @override
  String get name => 'previous';

  @override
  String get description => 'Revient au morceau précédent dans la file.';

  @override
  Map<String, Object?> get parametersSchema =>
      {'type': 'object', 'properties': const {}};

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Revenir au morceau précédent.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final service = ctx.ref.read(audioPlayerServiceProvider);
    if (service.queue.length < 2) {
      return AiToolResult.fail('Un seul morceau dans la file.');
    }
    final before = service.currentSong;
    await service.previous();
    final now = service.currentSong;
    if (now == null || now == before) {
      return AiToolResult.ok('Morceau précédent.');
    }
    return AiToolResult.ok('${songLabel(now)}.');
  }
}

class ToggleShuffleTool extends AiTool {
  const ToggleShuffleTool();

  @override
  String get name => 'toggle_shuffle';

  @override
  String get description => 'Active ou désactive la lecture aléatoire.';

  @override
  Map<String, Object?> get parametersSchema =>
      {'type': 'object', 'properties': const {}};

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Activer/désactiver l’aléatoire.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final service = ctx.ref.read(audioPlayerServiceProvider);
    await service.toggleShuffle();
    return AiToolResult.ok(
      service.isShuffleEnabled
          ? 'Lecture aléatoire activée.'
          : 'Lecture aléatoire désactivée.',
    );
  }
}

class CycleRepeatTool extends AiTool {
  const CycleRepeatTool();

  @override
  String get name => 'cycle_repeat';

  @override
  String get description =>
      'Change le mode de répétition : désactivé → tout répéter → répéter le '
      'morceau → désactivé…';

  @override
  Map<String, Object?> get parametersSchema =>
      {'type': 'object', 'properties': const {}};

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Changer le mode de répétition.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final service = ctx.ref.read(audioPlayerServiceProvider);
    await service.cycleRepeatMode();
    final label = switch (service.loopMode) {
      LoopMode.all => 'répéter toute la file',
      LoopMode.one => 'répéter le morceau',
      LoopMode.off => 'répétition désactivée',
    };
    return AiToolResult.ok('Répétition : $label.');
  }
}

/// Waits for [playback] to *start*, not to end.
///
/// just_audio's play() completes only when playback stops, so awaiting it
/// held the tool — and the alarm that ran it, whose advance waits on the
/// tool — for the whole length of the music. A failure to load still
/// surfaces: it comes within [window]. Past it, the music is playing and a
/// later error is the player's to report.
Future<void> awaitPlaybackStart(
  Future<void> playback, {
  Duration window = const Duration(seconds: 3),
}) => Future.any([
  playback,
  Future<void>.delayed(window),
]);
