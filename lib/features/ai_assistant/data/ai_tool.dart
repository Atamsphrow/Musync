/// Les briques de l'assistant IA : ce qu'est un outil, ce qu'il reçoit et ce
/// qu'il rend.
///
/// Un outil est un verbe que l'app sait exécuter — jouer, mettre en pause,
/// chercher des paroles… Le LLM ne fait que choisir le verbe et ses
/// arguments (JSON) ; c'est l'app qui agit, jamais le modèle directement.
///
/// Tout le texte destiné à l'utilisateur est en français.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/utils/text_search.dart';
import 'package:musync/features/library/data/lyrics_text_index.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';

/// Un appel d'outil tel que le pont LLM l'a compris : un nom et des arguments.
class AiToolCall {
  final String name;
  final Map<String, Object?> args;

  const AiToolCall({required this.name, this.args = const {}});
}

/// Ce qu'un outil rend après exécution.
///
/// [message] est en français et s'affiche tel quel (snackbar, Journal).
/// [navigateTo]/[navigateArgs] demandent l'ouverture d'un écran existant
/// (éditeur de synchro…) : c'est T3 qui navigue, pas l'outil.
class AiToolResult {
  final bool ok;
  final String message;
  final String? navigateTo;
  final Object? navigateArgs;

  const AiToolResult({
    required this.ok,
    required this.message,
    this.navigateTo,
    this.navigateArgs,
  });

  factory AiToolResult.ok(
    String message, {
    String? navigateTo,
    Object? navigateArgs,
  }) =>
      AiToolResult(
        ok: true,
        message: message,
        navigateTo: navigateTo,
        navigateArgs: navigateArgs,
      );

  factory AiToolResult.fail(String message) =>
      AiToolResult(ok: false, message: message);
}

/// Arguments invalides : type inattendu, valeur manquante ou hors bornes.
///
/// Levée par les aides ci-dessous, jamais montrée telle quelle : l'exécuteur
/// la convertit en [AiToolResult] d'échec avec un message en français.
class AiToolArgError implements Exception {
  final String message;
  const AiToolArgError(this.message);
  @override
  String toString() => 'AiToolArgError: $message';
}

/// Ce dont un outil a besoin pour agir.
///
/// [runTool] permet à un outil d'en appeler un autre (ex. `schedule_action`
/// planifie `pause`) ; [hasTool] valide les noms sans exécuter ;
/// [requiresConfirmation] dit si un outil exige une confirmation (les
/// automatisations refusent ceux-là : personne ne confirme à 7h du matin).
class AiToolContext {
  final Ref ref;
  final Future<AiToolResult> Function(String tool, Map<String, Object?> args)
      runTool;
  final bool Function(String tool) hasTool;
  final bool Function(String tool) requiresConfirmation;

  const AiToolContext({
    required this.ref,
    required this.runTool,
    required this.hasTool,
    required this.requiresConfirmation,
  });
}

/// Un verbe de l'assistant.
abstract class AiTool {
  const AiTool();

  /// Nom appelé par le LLM, en snake_case : `play`, `sleep_timer`…
  String get name;

  /// Ce que fait l'outil, en français — c'est ce que lit le LLM.
  String get description;

  /// Description des arguments, montrée au LLM — PAS un JSON Schema.
  ///
  /// Les valeurs sont des descriptions en prose (« string, optionnel — … »),
  /// interpolées telles quelles dans le prompt système
  /// (`AiToolRegistry._schemaLine`) ; aucun validateur JSON Schema ne les
  /// reçoit jamais, et `assistant_controller` ne fait que `containsKey`.
  /// Ne pas les convertir en schémas objets sans adapter aussi ce rendu
  /// texte et la validation — la forme chaîne est la convention du projet.
  Map<String, Object?> get parametersSchema;

  /// Vrai quand l'exécution exige une confirmation explicite (dialogue T3) :
  /// tags, suppression de fichier, écritures en lot.
  bool get requiresConfirmation => false;

  /// Texte du dialogue de confirmation : ce qui va exactement se passer.
  /// Lecture seule — ne doit jamais écrire.
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  );

  /// Exécute. Ne jette jamais pour un argument invalide : rend un échec avec
  /// un message en français. Ne jette que pour un vrai problème technique,
  /// que l'exécuteur convertit aussi en échec propre.
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  );
}

// ---- aides d'arguments --------------------------------------------------

String reqString(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v is String && v.trim().isNotEmpty) return v.trim();
  throw AiToolArgError('Argument « $key » manquant ou vide.');
}

String? optString(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v == null) return null;
  if (v is String && v.trim().isNotEmpty) return v.trim();
  if (v is String) return null;
  throw AiToolArgError('Argument « $key » : texte attendu.');
}

int reqInt(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v is int) return v;
  if (v is double && v == v.roundToDouble()) return v.toInt();
  throw AiToolArgError('Argument « $key » : nombre entier attendu.');
}

int? optInt(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v == null) return null;
  if (v is int) return v;
  if (v is double && v == v.roundToDouble()) return v.toInt();
  throw AiToolArgError('Argument « $key » : nombre entier attendu.');
}

bool optBool(Map<String, Object?> args, String key, {bool orElse = false}) {
  final v = args[key];
  if (v == null) return orElse;
  if (v is bool) return v;
  throw AiToolArgError('Argument « $key » : vrai/faux attendu.');
}

Map<String, Object?> optMap(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v == null) return const {};
  if (v is Map) return v.cast<String, Object?>();
  throw AiToolArgError('Argument « $key » : objet attendu.');
}

// ---- aides bibliothèque -------------------------------------------------

/// Toute la bibliothèque, ou vide si elle n'est pas lisible.
Future<List<Song>> librarySongs(Ref ref) async {
  try {
    return await ref.read(songListProvider.future);
  } catch (_) {
    return const [];
  }
}

/// Les morceaux correspondant à [query], meilleur score d'abord.
///
/// EXACTEMENT le même pipeline que la recherche bibliothèque :
/// - mêmes clés ([songSearchKey] : titre + artiste pliés par `foldForSearch`),
/// - sur TOUTE la bibliothèque (`songListProvider`), jamais l'onglet courant.
///
/// Deux niveaux : la sous-chaîne exacte d'abord (c'est ce que la recherche
/// trouve), puis tous-les-mots-dans-le-désordre — « Juice WRLD lean wit me »
/// trouve « Lean Wit Me » de Juice WRLD alors que l'ordre diffère, ce que la
/// sous-chaîne seule rate.
List<Song> matchSongs(List<Song> songs, String query) {
  final q = foldForSearch(query.trim());
  if (q.isEmpty) return const [];
  final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final exact = <Song>[];
  final allWords = <Song>[];
  for (final s in songs) {
    final key = songSearchKey(s);
    if (key.contains(q)) {
      exact.add(s);
    } else if (words.length > 1 && words.every(key.contains)) {
      allWords.add(s);
    }
  }
  return [...exact, ...allWords];
}

/// Les tournures qui annoncent un vers plutôt qu'un titre : « la chanson
/// qui dit … », « le son qui fait … ». Retirées avant de chercher.
final RegExp _verseLead = RegExp(
  r"^\s*(?:(?:la|le|une|un)\s+)?(?:chanson|musique|morceau|son|titre|track)"
  r"\s+(?:qui|où|ou|avec)\s+(?:dit|disent|chante|fait|parle\s+de|y\s+a)"
  '\\s*[:«"\']*',
  caseSensitive: false,
);

/// Guillemets et espaces autour du vers.
final RegExp _verseQuotes = RegExp('^[\\s«"\']+|[\\s»"\']+\$');

/// La requête sans sa tournure d'annonce ni guillemets autour du vers.
String verseQuery(String query) =>
    query.replaceFirst(_verseLead, '').replaceAll(_verseQuotes, '');

/// Les morceaux trouvés par leurs paroles, hors ceux de [already], avec le
/// vers correspondant. Vide pour une requête trop courte : presque toutes
/// les paroles la contiendraient. Partagé par search_library et play.
Future<Map<Song, String>> lyricsMatches(
  Ref ref,
  List<Song> songs,
  String query, {
  List<Song> already = const [],
}) async {
  final folded = foldLyricsForSearch(verseQuery(query));
  if (folded.length < kLyricsSearchMinLength) return const {};
  final index = await ref.read(lyricsSearchIndexProvider.future);
  final skip = {for (final s in already) s.filePath};
  return {
    for (final song in songs)
      if (!skip.contains(song.filePath))
        if (index[song.filePath] case final entry?
            when entry.folded.contains(folded))
          song: lyricsSnippet(entry.lines, folded) ?? '',
  };
}

/// « « titre » — artiste », pour les messages.
String songLabel(Song s) => '« ${s.title} » — ${s.artist}';
