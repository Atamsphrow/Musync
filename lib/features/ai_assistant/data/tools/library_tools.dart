/// Outils de bibliothèque : recherche, lecture d'un artiste en aléatoire,
/// statistiques, création de file nommée.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/media_store.dart';
import 'package:musync/core/utils/text_search.dart';
import 'package:musync/features/ai_assistant/data/ai_tool.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/lyrics_text_index.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/player/providers/named_queue_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

class SearchLibraryTool extends AiTool {
  const SearchLibraryTool();

  @override
  String get name => 'search_library';

  @override
  String get description =>
      'Cherche dans la bibliothèque : titre, artiste, puis paroles '
      '(un vers dont on se souvient). Rend le nombre de résultats et les '
      'premiers : sert à répondre aux questions comme « quels morceaux de '
      'X ? » ou « quelle chanson dit … ? ». Ne joue rien.';

  @override
  Map<String, Object?> get parametersSchema => {
        'type': 'object',
        'properties': {
          'query': 'string, requis — texte à chercher',
        },
      };

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final q = optString(args, 'query');
    return q == null ? 'Chercher dans la bibliothèque.' : 'Chercher « $q ».';
  }

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final q = reqString(args, 'query');
    final songs = await librarySongs(ctx.ref);
    final byName = matchSongs(songs, q);
    final verses = await _lyricsMatches(ctx.ref, songs, q, byName);
    final matches = [...byName, ...verses.keys];
    if (matches.isEmpty) {
      return AiToolResult.fail('Aucun résultat pour « $q ».');
    }
    final shown = matches
        .take(5)
        .map((song) {
          final verse = verses[song];
          return verse == null || verse.isEmpty
              ? songLabel(song)
              : '${songLabel(song)} (paroles : « $verse »)';
        })
        .join(' ; ');
    final more = matches.length > 5 ? ' (+${matches.length - 5} autres)' : '';
    final word = matches.length > 1 ? 'résultats' : 'résultat';
    return AiToolResult.ok(
      '${matches.length} $word pour « $q » : $shown$more',
    );
  }
}

/// Les morceaux trouvés par leurs paroles, hors ceux déjà trouvés par le
/// titre ou l'artiste, avec le vers correspondant. Vide pour une requête
/// trop courte : presque toutes les paroles la contiendraient.
Future<Map<Song, String>> _lyricsMatches(
  Ref ref,
  List<Song> songs,
  String query,
  List<Song> already,
) async {
  final folded = foldLyricsForSearch(query);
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

class PlayArtistShuffledTool extends AiTool {
  const PlayArtistShuffledTool();

  @override
  String get name => 'play_artist_shuffled';

  @override
  String get description =>
      'Joue tous les morceaux d’un artiste en aléatoire '
      '(« mets du Juice en aléatoire »). Active l’aléatoire si besoin.';

  @override
  Map<String, Object?> get parametersSchema => {
        'type': 'object',
        'properties': {
          'artist': 'string, requis — nom d’artiste',
        },
      };

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final a = optString(args, 'artist');
    return a == null ? 'Jouer un artiste en aléatoire.' : 'Jouer « $a » en aléatoire.';
  }

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final artist = reqString(args, 'artist');
    final q = foldForSearch(artist);
    final matches = [
      for (final s in await librarySongs(ctx.ref))
        if (foldForSearch(s.artist).contains(q)) s,
    ];
    if (matches.isEmpty) {
      return AiToolResult.fail(
        'Aucun morceau de « $artist » dans la bibliothèque.',
      );
    }
    final service = ctx.ref.read(audioPlayerServiceProvider);
    // Mélanger d'abord : activer le shuffle après `playSong` garde le
    // morceau en cours, donc le premier morceau était toujours
    // `matches.first` — pas vraiment aléatoire.
    final shuffled = List.of(matches)..shuffle();
    await service.playSong(shuffled.first, queue: shuffled, index: 0);
    if (!service.isShuffleEnabled) await service.toggleShuffle();
    final word = matches.length > 1 ? 'morceaux' : 'morceau';
    return AiToolResult.ok(
      '« $artist » en aléatoire (${matches.length} $word).',
    );
  }
}

class LibraryStatsTool extends AiTool {
  const LibraryStatsTool();

  @override
  String get name => 'library_stats';

  @override
  String get description =>
      'Statistiques de la bibliothèque : nombre de morceaux, et combien ont '
      'des paroles synchronisées, simples ou aucune. Sert à répondre à '
      '« combien de morceaux sans paroles ? ».';

  @override
  Map<String, Object?> get parametersSchema =>
      {'type': 'object', 'properties': const {}};

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Compter la bibliothèque.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final songs = await librarySongs(ctx.ref);
    final counts = ctx.ref.read(lyricsStatusCountsProvider);
    String n(LyricsStatus s) => '${counts[s] ?? '…'}';
    return AiToolResult.ok(
      'Bibliothèque : ${songs.length} morceaux — '
      '${n(LyricsStatus.synced)} synchronisés, '
      '${n(LyricsStatus.plain)} simples, '
      '${n(LyricsStatus.none)} sans paroles.',
    );
  }
}

/// Groupes de doublons : même titre + même artiste (insensible à la casse
/// et aux accents), fichiers différents. Un morceau sans titre ne forme pas
/// de « doublon » sur la seule base de l'artiste.
Future<List<List<Song>>> _duplicateGroups(Ref ref) async {
  final groups = <(String, String), List<Song>>{};
  for (final s in await librarySongs(ref)) {
    // C16 : sans titre, pas de regroupement — deux morceaux différents du
    // même artiste, tous deux sans titre, ne sont pas des doublons.
    if (s.title.trim().isEmpty) continue;
    // Clé record, pas une chaîne concaténée : `|` dans un titre faisait
    // collisionner deux paires distinctes (`A|B`+`C` vs `A`+`B|C`).
    final key = (foldForSearch(s.title), foldForSearch(s.artist));
    groups.putIfAbsent(key, () => []).add(s);
  }
  return groups.values.where((g) => g.length > 1).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
}

class FindDuplicatesTool extends AiTool {
  const FindDuplicatesTool();

  @override
  String get name => 'find_duplicates';

  @override
  String get description =>
      'Trouve les morceaux en double : même titre et même artiste (insensible '
      'à la casse et aux accents), mais fichiers différents — les noms de '
      'fichiers peuvent différer. Rend chaque groupe avec les chemins et la '
      'durée, pour décider quoi garder. Ne supprime rien : la suppression se '
      'fait ensuite morceau par morceau avec delete_file, ou en lot avec '
      'delete_duplicates.';

  @override
  Map<String, Object?> get parametersSchema => {
        'type': 'object',
        'properties': const {},
      };

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async =>
      'Chercher les morceaux en double.';

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final dupes = await _duplicateGroups(ctx.ref);
    if (dupes.isEmpty) {
      return AiToolResult.ok(
        'Aucun doublon : chaque couple titre+artiste est unique.',
      );
    }
    String dur(Song s) {
      final sec = (s.duration / 1000).round();
      return '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';
    }

    final total = dupes.fold<int>(0, (n, g) => n + g.length);
    final shown = dupes.take(8).map((g) {
      final files = g.map((s) => '${s.filePath} (${dur(s)})').join(' ; ');
      return '${songLabel(g.first)} — ${g.length} fichiers : $files';
    }).join('\n');
    final more =
        dupes.length > 8 ? '\n(+${dupes.length - 8} autres groupes)' : '';
    final gw = dupes.length > 1 ? 'groupes' : 'groupe';
    final fw = total > 1 ? 'fichiers' : 'fichier';
    return AiToolResult.ok(
      '$total $fw en double, ${dupes.length} $gw :\n$shown$more',
    );
  }
}

/// Plan de suppression figé par [DeleteDuplicatesTool.describeAction] :
/// le morceau gardé et ceux à supprimer, par groupe.
typedef _DuplicatePlan = List<({Song keep, List<Song> delete})>;

/// Clé interne du plan — jamais un argument du modèle, ajoutée par
/// [describeAction] après la validation stricte des arguments.
const _planKey = '__musync_duplicate_plan';

/// Dernier plan connu, quand [args] refuse l'écriture : le contrôleur passe
/// `const {}` quand le modèle omet « args », et écrire dans une Map
/// constante lèverait. [execute] y puise alors, au lieu de re-calculer.
/// Écrasé à chaque [describeAction], un seul dialogue de confirmation ne
/// pouvant être ouvert à la fois.
_DuplicatePlan? _fallbackPlan;

void _freezePlan(Map<String, Object?> args, _DuplicatePlan plan) {
  final frozen = List<({Song keep, List<Song> delete})>.unmodifiable(plan);
  try {
    args[_planKey] = frozen;
    // Un plan précédent en repli ne doit pas survivre : il daterait d'une
    // confirmation annulée.
    _fallbackPlan = null;
  } on UnsupportedError {
    _fallbackPlan = frozen;
  }
}

/// Le plan confirmé, ou null si [describeAction] n'a pas tourné avant
/// (appel direct d'[execute], sans confirmation : on re-calcule alors
/// comme avant, faute de plan confirmé à honorer).
_DuplicatePlan? _confirmedPlan(Map<String, Object?> args) {
  final raw = args[_planKey];
  if (raw is _DuplicatePlan) return List.of(raw);
  // Repli consommé d'un coup : un plan ne sert qu'à l'exécution qui suit
  // sa confirmation, jamais à un appel ultérieur sans describe.
  final fallback = _fallbackPlan;
  _fallbackPlan = null;
  return fallback == null ? null : List.of(fallback);
}

/// Supprime les doublons en gardant un fichier par groupe.
///
/// Le gardé est de préférence celui qui a des paroles synchronisées, sinon
/// le premier du groupe. DÉFINITIF, sans corbeille : la confirmation annonce
/// le nombre exact de fichiers supprimés.
///
/// Un groupe dont les entrées partagent le même chemin ne désigne qu'un seul
/// fichier : il est ignoré, jamais supprimé (C15).
class DeleteDuplicatesTool extends AiTool {
  const DeleteDuplicatesTool();

  @override
  String get name => 'delete_duplicates';

  @override
  String get description =>
      'Supprime les doublons : même titre+artiste (insensible casse/accents). '
      'Garde un fichier par groupe — de préférence celui qui a des paroles '
      'synchronisées. DÉFINITIF, sans corbeille.';

  @override
  Map<String, Object?> get parametersSchema => {
        'type': 'object',
        'properties': const {},
      };

  @override
  bool get requiresConfirmation => true;

  /// Pour chaque groupe de doublons : le morceau à garder et ceux à
  /// supprimer. Applique d'abord la réduction C15 (un morceau par chemin
  /// distinct) ; un groupe sans au moins deux chemins distincts n'a rien de
  /// supprimable.
  Future<_DuplicatePlan> _deletionPlan(
    AiToolContext ctx,
    List<List<Song>> dupes,
  ) async {
    final plan = <({Song keep, List<Song> delete})>[];
    for (final group in dupes) {
      final seenPaths = <String>{};
      final distinct = <Song>[
        for (final song in group)
          if (seenPaths.add(song.filePath)) song,
      ];
      if (distinct.length < 2) continue;
      final keep = await _keepOf(ctx, distinct);
      plan.add((
        keep: keep,
        delete: [for (final s in distinct) if (s.id != keep.id) s],
      ));
    }
    return plan;
  }

  /// Le fichier à garder : celui qui a des paroles synchronisées si l'un
  /// d'eux en a, sinon le premier.
  Future<Song> _keepOf(AiToolContext ctx, List<Song> group) async {
    final scanner = ctx.ref.read(lyricsStatusScannerProvider);
    for (final song in group) {
      try {
        if (await scanner.statusOf(song.filePath) == LyricsStatus.synced) {
          return song;
        }
      } catch (_) {
        // Statut illisible : on ne choisit pas sur ce critère.
      }
    }
    return group.first;
  }

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final dupes = await _duplicateGroups(ctx.ref);
    if (dupes.isEmpty) {
      throw const AiToolArgError('Aucun doublon dans la bibliothèque.');
    }
    // Fige le plan : execute ne re-calcule pas les groupes (TOCTOU) — ce
    // qui est supprimé est exactement ce qui a été confirmé.
    final plan = await _deletionPlan(ctx, dupes);
    _freezePlan(args, plan);
    // C15 : un groupe dont toutes les entrées partagent le même chemin n'a
    // rien de supprimable — on ne compte que les chemins distincts.
    var deletable = 0;
    for (final entry in plan) {
      deletable += entry.delete.length;
    }
    final skippedGroups = dupes.length - plan.length;
    if (deletable == 0) {
      throw const AiToolArgError(
        'Aucun doublon supprimable : les groupes trouvés désignent le même '
        'fichier.',
      );
    }
    final keptGroups = plan.length;
    final skippedNote = skippedGroups > 0
        ? ' — $skippedGroups groupe${skippedGroups > 1 ? 's' : ''} '
            'ignoré${skippedGroups > 1 ? 's' : ''} (même fichier listé '
            'plusieurs fois)'
        : '';
    return 'Supprimer DÉFINITIVEMENT $deletable fichier${deletable > 1 ? 's' : ''} en '
        'double ($keptGroups groupe${keptGroups > 1 ? 's' : ''}, 1 gardé par groupe — de préférence '
        'celui avec des paroles synchronisées)$skippedNote.';
  }

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    // Plan confirmé par describeAction ; sans lui (appel direct), calcul
    // comme avant.
    final frozen = _confirmedPlan(args);
    final dupes = frozen == null
        ? await _duplicateGroups(ctx.ref)
        : const <List<Song>>[];
    final plan = frozen ?? await _deletionPlan(ctx, dupes);
    final skippedGroups = frozen == null ? dupes.length - plan.length : 0;
    // Pas de retour anticipé sur un plan vide : quand des groupes existent
    // mais qu'aucun n'est supprimable (C15), le message doit quand même
    // dire « 0 fichier… (N groupe(s) ignoré(s)) », pas « Aucun doublon ».
    if (frozen == null && dupes.isEmpty) {
      return AiToolResult.ok('Aucun doublon : rien à supprimer.');
    }
    final service = ctx.ref.read(audioPlayerServiceProvider);
    var deleted = 0;
    var failed = 0;
    var cleanedGroups = 0;
    // Photo de la bibliothèque au moment de l'exécution : un morceau du
    // plan qui n'y est plus (parti entre la confirmation et l'exécution)
    // est ignoré, pas supprimé à l'aveugle.
    final byId = {for (final s in await librarySongs(ctx.ref)) s.id: s};
    for (final entry in plan) {
      final keep = entry.keep;
      cleanedGroups++;
      for (final planned in entry.delete) {
        final song = byId[planned.id];
        if (song == null) continue; // Déjà parti entre-temps.
        if (song.id == keep.id) continue;
        // Ceinture + bretelles : même si le gardé n'est pas le représentant
        // retenu pour son chemin, son chemin ne part jamais à la suppression.
        if (song.filePath == keep.filePath) continue;
        // Bilan exact : un fichier déjà absent n'est ni supprimé ni en
        // échec ; un rescan raté après une suppression réussie ne
        // transforme pas la suppression en échec (le fichier est parti,
        // seul l'index est périmé).
        var removed = false;
        try {
          // Ne jamais supprimer le fichier sous le lecteur.
          if (service.currentSong?.id == song.id) {
            if (service.queue.length > 1) {
              await service.next();
            } else {
              await service.stop();
            }
          }
          final index =
              service.queue.indexWhere((s) => s.id == song.id);
          if (index >= 0) await service.removeFromQueue(index);
          final file = File(song.filePath);
          final existed = await file.exists();
          if (existed) await file.delete();
          removed = existed;
        } catch (_) {
          failed++;
          continue;
        }
        try {
          await MediaStore.rescan(song.filePath);
        } catch (_) {
          // Rescan raté : index périmé seulement, la suppression a réussi.
        }
        if (removed) deleted++;
      }
    }
    ctx.ref.invalidate(songListProvider);
    final parts = <String>[
      '$deleted fichier${deleted > 1 ? 's' : ''} en double supprimé${deleted > 1 ? 's' : ''}',
    ];
    if (failed > 0) parts.add('$failed échec(s)');
    if (skippedGroups > 0) {
      parts.add(
        '$skippedGroups groupe${skippedGroups > 1 ? 's' : ''} '
        'ignoré${skippedGroups > 1 ? 's' : ''} (même fichier listé '
        'plusieurs fois)',
      );
    }
    return AiToolResult.ok(
      '${parts.join(', ')} ($cleanedGroups groupe${cleanedGroups > 1 ? 's' : ''} '
      'nettoyé${cleanedGroups > 1 ? 's' : ''}).',
    );
  }
}

class CreateNamedQueueTool extends AiTool {
  const CreateNamedQueueTool();

  @override
  String get name => 'create_named_queue';

  @override
  String get description =>
      'Crée une file nommée. Avec "query", à partir des résultats de '
      'recherche ; sans, à partir de la file de lecture actuelle. '
      '« shuffled: true » lance la file en aléatoire après création '
      '(« crée une file de Billie Eilish mélangée »).';

  @override
  Map<String, Object?> get parametersSchema => {
        'type': 'object',
        'properties': {
          'name': 'string, requis — nom de la file',
          'query':
              'string, optionnel — si donné, la file contient les résultats',
          'shuffled':
              'bool, optionnel — si vrai, la file est lancée en aléatoire '
              'après création',
        },
      };

  @override
  Future<String> describeAction(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final n = optString(args, 'name') ?? '…';
    return 'Créer la file « $n ».';
  }

  @override
  Future<AiToolResult> execute(
    AiToolContext ctx,
    Map<String, Object?> args,
  ) async {
    final name = reqString(args, 'name');
    final q = optString(args, 'query');
    final songs = q == null
        ? ctx.ref.read(audioPlayerServiceProvider).queue
        : matchSongs(await librarySongs(ctx.ref), q);
    if (songs.isEmpty) {
      return AiToolResult.fail(
        q == null ? 'La file de lecture est vide.' : 'Aucun résultat pour « $q ».',
      );
    }
    await ctx.ref
        .read(namedQueuesProvider.notifier)
        .createFromSongs(name, songs);
    final word = songs.length > 1 ? 'morceaux' : 'morceau';
    if (optBool(args, 'shuffled')) {
      final service = ctx.ref.read(audioPlayerServiceProvider);
      // Mélanger d'abord : voir PlayArtistShuffledTool — sinon le premier
      // morceau est toujours `songs.first`. La file nommée, elle, garde
      // son ordre d'origine (`songs` n'est pas modifié).
      final shuffled = List.of(songs)..shuffle();
      await service.playSong(shuffled.first, queue: shuffled, index: 0);
      if (!service.isShuffleEnabled) await service.toggleShuffle();
      return AiToolResult.ok(
        'File « $name » créée (${songs.length} $word), lecture en aléatoire.',
      );
    }
    return AiToolResult.ok(
      'File « $name » créée (${songs.length} $word).',
    );
  }
}
