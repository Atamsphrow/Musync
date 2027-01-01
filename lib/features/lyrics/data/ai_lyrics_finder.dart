/// Le service unique « trouver des paroles » (DESIGN.md §5).
///
/// Un seul chemin pour l'IA, le fond et le lot : résoudre l'identité,
/// chercher sur les sources configurées, scorer, intégrer quand c'est
/// sûr. Orchestration sans UI, réutilisable par l'outil IA, l'écran
/// lecteur et le fond.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/id3/tag_backup.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/services/permission_service.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/ai_lyrics_reformulator.dart';
import 'package:musync/features/lyrics/data/lyrics_confidence.dart';
import 'package:musync/features/lyrics/data/lyrics_mismatch_store.dart';
import 'package:musync/features/lyrics/data/lyrics_provenance.dart';
import 'package:musync/features/lyrics/data/lyrics_query_resolver.dart';
import 'package:musync/features/lyrics/data/lyrics_align.dart';
import 'package:musync/features/lyrics/data/lyrics_repository.dart';
import 'package:musync/features/lyrics/data/providers/lyrics_provider_interface.dart';
import 'package:musync/features/lyrics/providers/search_provider.dart';
import 'package:musync/features/lyrics/providers/tag_change_provider.dart';
import 'package:musync/features/settings/providers/ai_settings_provider.dart';
import 'package:musync/features/settings/providers/backup_provider.dart';
import 'package:musync/core/id3/id3_writer.dart';

enum LyricsFindVerdict { integrated, needsChoice, notFound, keptExisting }

/// Le résultat d'une recherche + tentative d'intégration.
class LyricsFindResult {
  final LyricsFindVerdict verdict;

  /// Meilleur candidat, quel que soit le seuil (null si rien trouvé).
  final LyricsSearchResult? best;

  /// Top 3 rescorés, pour l'affichage.
  final List<LyricsSearchResult> top;

  final double bestConfidence;

  /// La requête qui a produit le meilleur candidat.
  final String queriedTitle;
  final String queriedArtist;

  /// Vrai quand le meilleur venait de la devinette nom de fichier.
  final bool viaFilename;

  /// Vrai si des paroles existantes ont été remplacées.
  final bool replacedPrevious;

  /// Message en français, prêt à afficher.
  final String? note;

  /// Vrai quand la requête était de bonne qualité (pour SweepMemory :
  /// seul un « rien trouvé » sur une bonne requête mérite d'être cru).
  final bool queryGoodQuality;

  /// Vrai quand aucune recherche n'a abouti (sources injoignables) :
  /// un « rien trouvé » dans ce cas ne prouve rien et ne doit pas être
  /// mémorisé comme une absence confirmée.
  final bool searchesFailed;

  /// Vrai quand seuls les mots ont été rattachés aux paroles du fichier
  /// (store des mots, fichier intact) : rien n'a été écrit, donc pas
  /// d'annulation, et le fond ne doit pas afficher « paroles ajoutées ».
  final bool wordsAttached;

  const LyricsFindResult({
    required this.verdict,
    this.best,
    this.top = const [],
    this.bestConfidence = 0.0,
    this.queriedTitle = '',
    this.queriedArtist = '',
    this.viaFilename = false,
    this.replacedPrevious = false,
    this.note,
    this.queryGoodQuality = false,
    this.searchesFailed = false,
    this.wordsAttached = false,
  });
}

/// Similarité globale minimale (Dice sur les lignes pliées) entre les
/// paroles du fichier et celles du candidat pour rattacher les mots :
/// en dessous, ce n'est pas la même version.
const double kWordsAttachMinSimilarity = 0.90;

/// Part minimale des lignes du fichier appariées à l'identique (texte
/// plié) avec une ligne du candidat : en dessous, les mots ne sont pas
/// rattachés.
const double kWordsAttachMinLineMatch = 0.80;

/// Écart maximal entre le décalage d'une ligne appariée et le décalage
/// médian (même tolérance que `alignLyrics`) : une ligne qui s'en écarte
/// plus est une ligne d'un autre découpage, pas la même ligne décalée.
const Duration kWordsAttachPairTolerance = Duration(milliseconds: 1500);

/// Un mot qui commence plus de ceci avant sa ligne est un mot mal aligné :
/// la ligne entière perd ses mots plutôt que d'en garder un faux.
const Duration kWordsAttachMaxEarly = Duration(milliseconds: 200);

/// Un mot qui finit plus de ceci après la fin de sa ligne est un mot mal
/// aligné : même règle — la ligne entière perd ses mots.
const Duration kWordsAttachMaxOverrun = Duration(milliseconds: 200);

/// Plafond d'un candidat trouvé par une recherche reformulée sans durée
/// concordante : juste sous le seuil d'intégration automatique, donc
/// proposé mais jamais écrit seul.
const double kRewordedUnconfirmedCap = 0.79;

/// Vrai quand les deux durées sont connues et à moins de
/// [LyricsConfidence.durationCloseMs] l'une de l'autre.
bool _durationClose(int? candidateMs, int songMs) =>
    candidateMs != null &&
    songMs > 0 &&
    (candidateMs - songMs).abs() <= LyricsConfidence.durationCloseMs;

enum LyricsVerifyVerdict { plausible, suspicious, protected, unknown }

/// Le diagnostic de `verifyFor` : lecture seule, sans écriture.
class LyricsVerifyResult {
  final LyricsVerifyVerdict verdict;

  /// Le message en français, prêt à afficher.
  final String message;

  /// La recherche à sec qui fonde le diagnostic.
  final LyricsFindResult find;

  const LyricsVerifyResult({
    required this.verdict,
    required this.message,
    required this.find,
  });
}

class AiLyricsFinder {
  final LyricsRepository repository;
  final LyricsQueryResolver resolver;
  final LyricsProvenanceStore provenance;
  final TagBackupStore backups;

  /// Morceaux marqués « non correspondant » : jamais de recherche ni
  /// d'écriture automatique pour eux.
  final LyricsMismatchStore mismatchStore;

  /// Appelé après une écriture (invalidation des caches). En production :
  /// `TagChangeService.fileChanged`.
  final void Function(String filePath) fileChanged;

  /// Accès écriture (pas de prompt depuis un chemin automatique).
  final Future<bool> Function() hasWriteAccess;

  /// D'autres recherches proposées par l'IA quand les premières n'ont
  /// rien donné de sûr (voir `AiLyricsReformulator`). Null sans modèle
  /// configuré. Ne doit pas jeter ; une liste vide ne change rien.
  final Future<List<LyricsQuery>> Function(
    Song song,
    List<LyricsQuery> tried,
  )?
  reword;

  AiLyricsFinder({
    required this.repository,
    required this.resolver,
    required this.provenance,
    required this.backups,
    required this.mismatchStore,
    required this.fileChanged,
    Future<bool> Function()? hasWriteAccess,
    this.reword,
  }) : hasWriteAccess =
           hasWriteAccess ?? PermissionService.hasWriteAccess;

  /// Trouver et intégrer si sûr.
  ///
  /// [origin] est la provenance enregistrée en cas d'écriture.
  /// [dryRun] ne fait que décider : rien n'est écrit, le verdict
  /// `integrated` signifie alors « intégrerait ».
  /// [explicit] : demande explicite de l'utilisateur (assistant, outil
  /// de remplacement, diagnostic) — la marque « non correspondant » ne
  /// bloque que l'automatique, elle est ignorée ici. Par défaut faux :
  /// le balayage et l'auto-fetch restent bloqués pour un morceau marqué.
  Future<LyricsFindResult> findFor(
    Song song, {
    bool aiFallback = true,
    bool dryRun = false,
    bool explicit = false,
    bool reformulate = false,
    LyricsProvenanceOrigin origin = LyricsProvenanceOrigin.autoAi,
  }) async {
    // Marqué « non correspondant » : plus aucun téléchargement
    // automatique pour ce morceau — ni recherche (même pas la
    // résolution d'identité, qui peut appeler l'IA), ni écriture.
    // Une demande explicite passe outre : la marque ne bloque que
    // l'automatique (balayage, auto-fetch).
    if (!explicit &&
        await mismatchStore.isMismatched(
          song.filePath,
          title: song.title,
          artist: song.artist,
        )) {
      _log('marqué non correspondant', song, 0, '');
      return const LyricsFindResult(
        verdict: LyricsFindVerdict.keptExisting,
        note:
            'Morceau marqué non correspondant : aucune recherche automatique.',
      );
    }

    final resolved = await resolver.resolve(song, aiFallback: aiFallback);
    if (resolved.queries.isEmpty) {
      _log('rien trouvé', song, 0, '');
      return const LyricsFindResult(
        verdict: LyricsFindVerdict.notFound,
        note: 'Impossible de deviner le titre et l\'artiste de ce morceau.',
      );
    }

    final scored = <LyricsSearchResult>[];
    final seen = <String>{};
    var anySearchRan = false;
    Future<void> searchAndScore(
      List<LyricsQuery> queries, {
      bool reworded = false,
    }) async {
      for (final query in queries) {
        List<LyricsSearchResult> results;
        try {
          results = await repository.searchAll(
            title: query.title,
            artist: query.artist,
            album: query.album,
            durationMs: song.duration,
            filenameGuess: resolved.filenameGuess,
          );
          anySearchRan = true;
        } catch (_) {
          // Une requête ratée (source injoignable) ne condamne pas l'autre.
          continue;
        }
        // Un `/get` à 1,0 sur des tags contredits par le nom de fichier ne
        // doit plus être une certitude : plafonné à 0,80 (DESIGN.md §3).
        final contradicted =
            query.origin == LyricsQueryOrigin.tags &&
            filenameGuessContradictsQuery(
              resolved.filenameGuess,
              queryTitle: query.title,
              queryArtist: query.artist,
            );
        for (final result in results) {
          final score = scoreLyricsCandidate(
            candidateTitle: result.title,
            candidateArtist: result.artist,
            candidateAlbum: result.album,
            candidateDurationMs: result.durationMs,
            candidateHasSynced: result.hasSyncedLyrics,
            candidateHasWordTimings: result.hasWordTimings,
            queryTitle: query.title,
            queryArtist: query.artist,
            queryAlbum: query.album,
            queryDurationMs: song.duration,
            filenameGuess: resolved.filenameGuess,
          );
          var confidence = score.total;
          if (contradicted) confidence = confidence.clamp(0.0, 0.80);
          // Une requête reformulée par l'IA est une hypothèse : le candidat
          // est noté contre elle, pas contre le fichier. Sans durée
          // concordante, il est proposé, jamais écrit seul.
          if (reworded && !_durationClose(result.durationMs, song.duration)) {
            confidence = confidence.clamp(0.0, kRewordedUnconfirmedCap);
          }
          // Dédoublonnage entre les deux requêtes : même enregistrement
          // trouvé deux fois, on garde le meilleur score.
          final key = result.trackId != null
              ? 'id:${result.trackId}'
              : 'n:${result.source}|'
                    '${normalizeForConfidence(result.title)}|'
                    '${normalizeForConfidence(result.artist)}';
          final rescored = LyricsSearchResult(
            source: result.source,
            title: result.title,
            artist: result.artist,
            album: result.album,
            syncedLyrics: result.syncedLyrics,
            unsyncedLyrics: result.unsyncedLyrics,
            confidence: confidence,
            trackId: result.trackId,
            durationMs: result.durationMs,
          );
          if (seen.add(key)) {
            scored.add(rescored);
          } else {
            final at = scored.indexWhere(
              (r) =>
                  (r.trackId != null
                      ? 'id:${r.trackId}'
                      : 'n:${r.source}|'
                            '${normalizeForConfidence(r.title)}|'
                            '${normalizeForConfidence(r.artist)}') ==
                  key,
            );
            if (at >= 0 && confidence > scored[at].confidence) {
              scored[at] = rescored;
            }
          }
        }
      }
    }

    await searchAndScore(resolved.queries);

    // Rien de sûr : une ronde de recherches reformulées par l'IA, sur
    // demande explicite seulement (quota), et seulement si les sources
    // ont répondu — reformuler ne répare pas une panne réseau.
    final allQueries = [...resolved.queries];
    var reworded = const <LyricsQuery>[];
    final rewordFn = reword;
    if (reformulate &&
        rewordFn != null &&
        anySearchRan &&
        !scored.any(
          (r) => r.confidence >= LyricsConfidence.autoIntegrateConfidence,
        )) {
      try {
        reworded = [
          for (final q in await rewordFn(song, resolved.queries))
            if (!allQueries.any(q.sameAs)) q,
        ];
      } on Exception catch (e) {
        DebugLog.instance.info('Paroles', 'Reformulation impossible : $e');
      }
      if (reworded.isNotEmpty) {
        allQueries.addAll(reworded);
        await searchAndScore(reworded, reworded: true);
      }
    }

    // Stable : `sort` ne l'est pas, et deux candidats à égalité ne
    // doivent pas permuter entre deux recherches.
    final ranked = List<({int index, LyricsSearchResult result})>.generate(
      scored.length,
      (i) => (index: i, result: scored[i]),
      growable: false,
    )..sort((a, b) {
      final byConfidence = b.result.confidence.compareTo(a.result.confidence);
      return byConfidence != 0 ? byConfidence : a.index.compareTo(b.index);
    });
    final sorted = [for (final e in ranked) e.result];
    final top = sorted.take(3).toList();
    final bestConfidence = top.isEmpty ? 0.0 : top.first.confidence;

    // La requête qui a produit le meilleur candidat : celle dont le
    // titre/artiste rescorent le plus haut — en pratique on la retrouve
    // en rescorant le meilleur contre chaque requête.
    var queriedTitle = resolved.primary.title;
    var queriedArtist = resolved.primary.artist;
    var viaFilename = resolved.primary.origin != LyricsQueryOrigin.tags;
    LyricsQuery? bestQuery;
    if (top.isNotEmpty) {
      var bestScore = -1.0;
      for (final query in allQueries) {
        final score = scoreLyricsCandidate(
          candidateTitle: top.first.title,
          candidateArtist: top.first.artist,
          candidateAlbum: top.first.album,
          candidateDurationMs: top.first.durationMs,
          candidateHasSynced: top.first.hasSyncedLyrics,
          candidateHasWordTimings: top.first.hasWordTimings,
          queryTitle: query.title,
          queryArtist: query.artist,
          queryAlbum: query.album,
          queryDurationMs: song.duration,
          filenameGuess: resolved.filenameGuess,
        ).total;
        if (score > bestScore) {
          bestScore = score;
          bestQuery = query;
          queriedTitle = query.title;
          queriedArtist = query.artist;
          viaFilename = query.origin != LyricsQueryOrigin.tags;
        }
      }
    }

    // Le meilleur vient d'une recherche reformulée : on le dit, et ce
    // n'est pas une trouvaille « via le nom de fichier ».
    final fromReworded = bestQuery != null && reworded.contains(bestQuery);
    if (fromReworded) viaFilename = false;
    final rewordedNote = fromReworded
        ? ' Trouvées en cherchant « ${bestQuery.title} »'
              '${bestQuery.artist.isEmpty ? '' : ' — ${bestQuery.artist}'}.'
        : '';

    if (!anySearchRan) {
      // Aucune source n'a répondu : ce n'est pas une absence, c'est
      // une panne — rien ne doit être mémorisé comme « rien trouvé ».
      return LyricsFindResult(
        verdict: LyricsFindVerdict.notFound,
        note: 'Recherche impossible : aucune source de paroles ne répond.',
        queryGoodQuality: resolved.goodQuality,
        searchesFailed: true,
      );
    }

    final best = bestAutoMatch(
      sorted,
      minConfidence: LyricsConfidence.autoIntegrateConfidence,
    );
    if (best == null) {
      final verdict = bestConfidence >= LyricsConfidence.proposeConfidence
          ? LyricsFindVerdict.needsChoice
          : LyricsFindVerdict.notFound;
      final note = verdict == LyricsFindVerdict.needsChoice
          ? 'Paroles trouvées avec une confiance de '
                '${(bestConfidence * 100).round()} % — pas assez pour '
                'les intégrer seul.$rewordedNote'
          : 'Aucune parole trouvée avec assez de certitude.';
      _log(
        verdict == LyricsFindVerdict.needsChoice ? 'proposé' : 'refusé',
        song,
        bestConfidence,
        '$queriedTitle — $queriedArtist',
      );
      return LyricsFindResult(
        verdict: verdict,
        best: top.isEmpty ? null : top.first,
        top: top,
        bestConfidence: bestConfidence,
        queriedTitle: queriedTitle,
        queriedArtist: queriedArtist,
        viaFilename: viaFilename,
        note: note,
        queryGoodQuality: resolved.goodQuality,
      );
    }

    final current = await _readCurrent(song.filePath);
    final currentProvenance = await provenance.forPath(song.filePath);

    // Mots seuls : le fichier a déjà des paroles calées sans mots et le
    // meilleur candidat en a — on rattache les mots au store, sans jamais
    // réécrire le fichier. Les lignes du fichier ne bougent pas ; un
    // rattachement réussi court-circuite la réécriture que `_decideWrite`
    // autoriserait sinon pour un candidat mot à mot. Quand les textes
    // diffèrent, le rattachement échoue et le comportement existant
    // s'applique. Ré-attacher est idempotent : un balayage ultérieur
    // retrouve les mêmes mots et les réécrit tels quels. Pas besoin
    // d'aligner le candidat d'abord : les mots sont ré-ancrés par
    // décalage dans leur ligne, et ce décalage est invariant par
    // translation — un autre enregistrement ne décale que le début des
    // lignes, que les timestamps du fichier absorbent.
    if (current.synced != null &&
        current.synced!.isNotEmpty &&
        !current.synced!.hasWordTimings &&
        best.hasWordTimings) {
      final withWords = attachCandidateWords(
        fileLyrics: current.synced!,
        candidateLyrics: best.syncedLyrics!,
      );
      if (withWords != null) {
        if (!dryRun) {
          await repository.saveWordTimings(song.filePath, withWords);
          fileChanged(song.filePath);
        }
        _log(
          'mots rattachés',
          song,
          best.confidence,
          '$queriedTitle — $queriedArtist',
        );
        return LyricsFindResult(
          verdict: LyricsFindVerdict.keptExisting,
          best: best,
          top: top,
          bestConfidence: best.confidence,
          queriedTitle: queriedTitle,
          queriedArtist: queriedArtist,
          viaFilename: viaFilename,
          wordsAttached: true,
          note: dryRun
              ? 'Rattacherait les mots aux paroles de « ${song.title} » — '
                  '${song.artist} (source ${best.source}).'
              : 'Mots rattachés aux paroles de « ${song.title} » — '
                  '${song.artist} (source ${best.source}).',
          queryGoodQuality: resolved.goodQuality,
        );
      }
    }

    final decision = _decideWrite(
      best: best,
      current: current,
      currentProvenance: currentProvenance,
    );
    if (decision != null) {
      // Refus de principe (protégé, calé gardé) : rien d'écrit, on
      // propose.
      _log('gardé', song, best.confidence, '$queriedTitle — $queriedArtist');
      return LyricsFindResult(
        verdict: decision,
        best: best,
        top: top,
        bestConfidence: best.confidence,
        queriedTitle: queriedTitle,
        queriedArtist: queriedArtist,
        viaFilename: viaFilename,
        note: _keptNote(best, current, currentProvenance),
        queryGoodQuality: resolved.goodQuality,
      );
    }

    if (dryRun) {
      return LyricsFindResult(
        verdict: LyricsFindVerdict.integrated,
        best: best,
        top: top,
        bestConfidence: best.confidence,
        queriedTitle: queriedTitle,
        queriedArtist: queriedArtist,
        viaFilename: viaFilename,
        replacedPrevious: _hasAnyLyrics(current),
        note: 'Intégrerait « ${best.title} » — ${best.artist} '
            '(confiance ${(best.confidence * 100).round()} %).',
        queryGoodQuality: resolved.goodQuality,
      );
    }

    final written = await _integrate(
      song: song,
      best: best,
      current: current,
      queriedTitle: queriedTitle,
      queriedArtist: queriedArtist,
      viaFilename: viaFilename,
      origin: origin,
    );
    if (written == null) {
      return LyricsFindResult(
        verdict: LyricsFindVerdict.keptExisting,
        best: best,
        top: top,
        bestConfidence: best.confidence,
        queriedTitle: queriedTitle,
        queriedArtist: queriedArtist,
        viaFilename: viaFilename,
        note: 'Écriture impossible : sauvegarde ou accès refusé, '
            'rien n\'a été modifié.',
        queryGoodQuality: resolved.goodQuality,
      );
    }
    _log('intégré', song, best.confidence, '$queriedTitle — $queriedArtist');
    final kind = best.hasSyncedLyrics ? 'synchronisées' : 'simples';
    return LyricsFindResult(
      verdict: LyricsFindVerdict.integrated,
      best: best,
      top: top,
      bestConfidence: best.confidence,
      queriedTitle: queriedTitle,
      queriedArtist: queriedArtist,
      viaFilename: viaFilename,
      replacedPrevious: _hasAnyLyrics(current),
      note: 'Paroles $kind intégrées pour « ${song.title} » — '
          '${song.artist} (source ${best.source}, '
          'confiance ${(best.confidence * 100).round()} %).$rewordedNote',
      queryGoodQuality: resolved.goodQuality,
    );
  }

  /// Remplace les paroles du morceau en cours par [candidate], sur choix
  /// explicite de l'utilisateur (confirmation déjà obtenue par l'appelant).
  ///
  /// Même garde-fous d'écriture que `findFor` (backup strict, pas de
  /// texte seul sur du calé), sauf la protection des paroles utilisateur :
  /// l'utilisateur a choisi, il peut les remplacer.
  Future<LyricsFindResult> replaceWith(
    Song song,
    LyricsSearchResult candidate, {
    LyricsProvenanceOrigin origin = LyricsProvenanceOrigin.autoAi,
    String queriedTitle = '',
    String queriedArtist = '',
  }) async {
    final current = await _readCurrent(song.filePath);
    if (!candidate.hasSyncedLyrics &&
        current.synced != null &&
        current.synced!.isNotEmpty) {
      return LyricsFindResult(
        verdict: LyricsFindVerdict.keptExisting,
        best: candidate,
        bestConfidence: candidate.confidence,
        note: 'Le fichier a déjà des paroles calées : un résultat en '
            'texte seul ne les remplace pas.',
      );
    }
    final written = await _integrate(
      song: song,
      best: candidate,
      current: current,
      queriedTitle: queriedTitle.isEmpty ? song.title : queriedTitle,
      queriedArtist: queriedArtist.isEmpty ? song.artist : queriedArtist,
      viaFilename: false,
      origin: origin,
    );
    if (written == null) {
      return LyricsFindResult(
        verdict: LyricsFindVerdict.keptExisting,
        best: candidate,
        bestConfidence: candidate.confidence,
        note: 'Écriture impossible : sauvegarde ou accès refusé, '
            'rien n\'a été modifié.',
      );
    }
    return LyricsFindResult(
      verdict: LyricsFindVerdict.integrated,
      best: candidate,
      bestConfidence: candidate.confidence,
      replacedPrevious: _hasAnyLyrics(current),
      note: 'Paroles remplacées pour « ${song.title} » — ${song.artist}.',
    );
  }

  /// Diagnostiquer les paroles actuelles, sans rien écrire.
  Future<LyricsVerifyResult> verifyFor(Song song) async {
    final current = await _readCurrent(song.filePath);
    final currentProvenance = await provenance.forPath(song.filePath);
    final hasCurrent = _hasAnyLyrics(current);
    // Demande explicite (outil Vérifier) : la marque « non
    // correspondant » ne bloque pas le diagnostic.
    final find = await findFor(song, dryRun: true, explicit: true);

    if (!hasCurrent) {
      return LyricsVerifyResult(
        verdict: LyricsVerifyVerdict.unknown,
        message: _noLyricsMessage(song, find),
        find: find,
      );
    }

    if (currentProvenance?.isUserOrigin ?? false) {
      return LyricsVerifyResult(
        verdict: LyricsVerifyVerdict.protected,
        message: 'Paroles protégées : elles viennent de toi (collées, '
            'éditées ou calées à la main). Le diagnostic est donné, le '
            'remplacement n\'est que proposé.'
            '${find.best == null ? '' : ' Candidat : '
                '« ${find.best!.title} » — ${find.best!.artist} '
                '(confiance ${(find.bestConfidence * 100).round()} %).'}',
        find: find,
      );
    }

    final best = find.best;
    if (best != null &&
        best.confidence >= LyricsConfidence.autoIntegrateConfidence) {
      // Même enregistrement que l'actuel ? Même id LRCLIB, ou texte
      // identique à 90 %+ après pliage.
      final sameId =
          best.trackId != null && best.trackId == currentProvenance?.trackId;
      final sameText = _textSimilarity(
            _currentText(current),
            _candidateText(best),
          ) >=
          0.90;
      if (sameId || sameText) {
        return LyricsVerifyResult(
          verdict: LyricsVerifyVerdict.plausible,
          message: 'Paroles plausibles : elles correspondent à '
              '« ${best.title} » — ${best.artist} '
              '(confiance ${(best.confidence * 100).round()} %).',
          find: find,
        );
      }
      // Candidat sûr, texte différent, provenance auto basse ou absente
      // (ou texte seul actuel contre candidat synchro) : suspect.
      final weakProvenance =
          currentProvenance == null || currentProvenance.isLowConfidenceAuto;
      final plainVsSynced =
          (current.synced == null || current.synced!.isEmpty) &&
          best.hasSyncedLyrics;
      if (weakProvenance || plainVsSynced) {
        return LyricsVerifyResult(
          verdict: LyricsVerifyVerdict.suspicious,
          message: 'Ces paroles semblent être celles d\'un autre morceau : '
              'le meilleur candidat est « ${best.title} » — '
              '${best.artist} (source ${best.source}, confiance '
              '${(best.confidence * 100).round()} %).',
          find: find,
        );
      }
    }

    return LyricsVerifyResult(
      verdict: LyricsVerifyVerdict.plausible,
      message: 'Paroles plausibles : aucun candidat assez sûr ne les '
          'contredit.',
      find: find,
    );
  }

  /// Message quand le fichier n'a pas de paroles : au lieu de s'arrêter
  /// là, présenter ce que la recherche en ligne a trouvé (ou pas).
  ///
  /// La vérification n'écrit jamais : un candidat sûr est présenté comme
  /// trouvaille, pas comme paroles intégrées.
  String _noLyricsMessage(Song song, LyricsFindResult find) {
    const lead = 'Ce morceau n\'a pas de paroles dans son fichier.';
    switch (find.verdict) {
      case LyricsFindVerdict.integrated:
        // dryRun : « intégrerait » — la vérification n'écrit jamais.
        final best = find.best;
        if (best == null) return lead;
        return '$lead Trouvé en ligne : « ${best.title} » — '
            '${best.artist} (${best.source}, confiance '
            '${(best.confidence * 100).round()} %).';
      case LyricsFindVerdict.needsChoice:
        final lines = [
          for (var i = 0; i < find.top.length; i++)
            '${i + 1}. « ${find.top[i].title} » — ${find.top[i].artist} '
                '(${find.top[i].source}, confiance '
                '${(find.top[i].confidence * 100).round()} %)'
                '${find.top[i].hasSyncedLyrics ? ', synchronisées' : ', texte seul'}',
        ];
        return '$lead Plusieurs candidats possibles '
            '(confiance insuffisante pour intégrer seul) :\n'
            '${lines.join('\n')}';
      case LyricsFindVerdict.notFound:
        if (find.searchesFailed) {
          return '$lead La recherche en ligne n\'a pas abouti '
              '(aucune source ne répond).';
        }
        final title = find.queriedTitle.isEmpty
            ? song.title
            : find.queriedTitle;
        final artist = find.queriedArtist.isEmpty
            ? song.artist
            : find.queriedArtist;
        return '$lead Aucune parole trouvée en ligne pour '
            '« $title » — $artist.';
      case LyricsFindVerdict.keptExisting:
        // Ne devrait pas arriver sans paroles dans le fichier (rien à
        // garder) : présenter le meilleur candidat s'il y en a un.
        final best = find.best;
        if (best == null) return lead;
        return '$lead Meilleur candidat : « ${best.title} » — '
            '${best.artist} (confiance '
            '${(best.confidence * 100).round()} %).';
    }
  }

  // ---- décision ---------------------------------------------------------

  /// Null quand l'écriture peut avoir lieu, sinon le verdict de refus.
  LyricsFindVerdict? _decideWrite({
    required LyricsSearchResult best,
    required LyricsPair current,
    required LyricsProvenance? currentProvenance,
  }) {
    // Idempotent : un balayage répété ne doit pas réécrire des paroles
    // identiques et spammer l'Historique avec des écritures sans effet.
    final sameSynced = best.hasSyncedLyrics &&
        current.synced != null &&
        best.syncedLyrics!.toLrc() == current.synced!.toLrc();
    final samePlain = !best.hasSyncedLyrics &&
        current.unsynced != null &&
        best.unsyncedLyrics?.text == current.unsynced!.text;
    if (sameSynced || samePlain) return LyricsFindVerdict.keptExisting;
    // Paroles d'origine utilisateur : l'IA propose, ne remplace jamais seule.
    if (currentProvenance?.isUserOrigin ?? false) {
      return LyricsFindVerdict.needsChoice;
    }
    final hasSynced = current.synced != null && current.synced!.isNotEmpty;
    final hasPlain =
        current.unsynced != null && current.unsynced!.text.trim().isNotEmpty;
    // Texte seul sur du calé : jamais écraser.
    if (!best.hasSyncedLyrics && hasSynced) {
      return LyricsFindVerdict.keptExisting;
    }
    if (hasSynced && best.hasSyncedLyrics) {
      // Calé existant : on ne réécrit que par du mot à mot — un calé
      // ligne à ligne ne vaut pas une réécriture — et seulement ce que
      // l'app a elle-même écrit à basse confiance, ou ce qui date
      // d'avant la provenance.
      if (best.hasWordTimings &&
          (currentProvenance == null ||
              currentProvenance.isLowConfidenceAuto)) {
        return null;
      }
      return LyricsFindVerdict.keptExisting;
    }
    if (!hasSynced && !hasPlain) return null; // rien : écrire.
    if (!hasSynced && hasPlain && best.hasSyncedLyrics) return null;
    // Texte seul existant, candidat texte seul : proposer, ne pas
    // remplacer une devinette par une autre sans voir.
    if (!hasSynced && hasPlain && !best.hasSyncedLyrics) {
      return LyricsFindVerdict.needsChoice;
    }
    return null;
  }

  String _keptNote(
    LyricsSearchResult best,
    LyricsPair current,
    LyricsProvenance? currentProvenance,
  ) {
    if (currentProvenance?.isUserOrigin ?? false) {
      return 'Ce morceau a déjà des paroles (protégées). Dis-moi '
          '« remplace-les par celles de ${best.title} » si tu veux que je '
          'les remplace.';
    }
    final hasSynced = current.synced != null && current.synced!.isNotEmpty;
    if (hasSynced && !best.hasSyncedLyrics) {
      return 'Le fichier a déjà des paroles calées : un résultat en '
          'texte seul ne les remplace pas.';
    }
    return 'Ce morceau a déjà des paroles synchronisées de confiance '
        'suffisante — gardées telles quelles.';
  }

  // ---- écriture ---------------------------------------------------------

  /// Écrit [best] dans le fichier (backup + Historique + provenance).
  ///
  /// Null quand l'écriture n'a pas eu lieu : pas d'accès, sauvegarde
  /// impossible (pas d'écriture silencieuse sans annulation possible),
  /// ou écriture non confirmée à la relecture. Dans ce dernier cas la
  /// sauvegarde n'est pas jetée (audit P11) : l'écriture partielle
  /// éventuelle reste annulable.
  Future<bool?> _integrate({
    required Song song,
    required LyricsSearchResult best,
    required LyricsPair current,
    required String queriedTitle,
    required String queriedArtist,
    required bool viaFilename,
    required LyricsProvenanceOrigin origin,
  }) async {
    if (!await hasWriteAccess()) return null;
    final canUndo = await backups.capture(song.filePath);
    if (!canUndo) return null;
    try {
      await repository.embedLyrics(
        song.filePath,
        synced: best.syncedLyrics,
        unsynced: best.unsyncedLyrics,
        // LyricsPlus and lrc.red time another recording: re-time them to
        // the file's own timings before writing.
        alignToExisting: isOtherRecordingSource(best.source),
      );
    } catch (e, stack) {
      DebugLog.instance.error(
        'Paroles IA',
        'Échec de l\'écriture pour ${song.title}',
        error: e,
        stackTrace: stack,
      );
      // A write that broke off half way may have changed the file: its
      // backup is the way back, kept in the history — not discarded.
      if (writeMayHaveChangedFile(e)) {
        await backups.markWritten(song.filePath);
      } else {
        await backups.discardLatest(song.filePath);
      }
      return null;
    }
    await backups.markWritten(song.filePath);
    // Relecture : l'écriture n'est « écrite » que si les paroles sont
    // bien là et que l'audio n'a pas bougé (le writer vérifie déjà
    // l'offset ; ici on vérifie la présence des paroles).
    final after = await _readCurrent(song.filePath);
    final present = best.hasSyncedLyrics
        ? after.synced != null && after.synced!.isNotEmpty
        : after.unsynced != null && after.unsynced!.text.trim().isNotEmpty;
    if (!present) {
      DebugLog.instance.warning(
        'Paroles IA',
        'Écriture non confirmée à la relecture pour ${song.title}',
      );
      return null;
    }
    await provenance.record(
      song.filePath,
      LyricsProvenance(
        source: best.source,
        trackId: best.trackId,
        title: best.title,
        artist: best.artist,
        confidence: best.confidence,
        queryTitle: queriedTitle,
        queryArtist: queriedArtist,
        viaFilename: viaFilename,
        origin: origin,
        embeddedAt: DateTime.now(),
      ),
    );
    await provenance.save();
    fileChanged(song.filePath);
    return true;
  }

  Future<LyricsPair> _readCurrent(String filePath) async {
    try {
      final pair = await repository.readLyrics(filePath);
      return pair;
    } catch (_) {
      // Illisible : on agit comme s'il n'y avait rien — l'écriture
      // tranchera, avec sa sauvegarde.
      return (synced: null, unsynced: null);
    }
  }

  static bool _hasAnyLyrics(LyricsPair pair) =>
      (pair.synced != null && pair.synced!.isNotEmpty) ||
      (pair.unsynced != null && pair.unsynced!.text.trim().isNotEmpty);

  static String _currentText(LyricsPair pair) {
    if (pair.synced != null && pair.synced!.isNotEmpty) {
      return pair.synced!.toLrc();
    }
    return pair.unsynced?.text ?? '';
  }

  static String _candidateText(LyricsSearchResult result) {
    if (result.hasSyncedLyrics) return result.syncedLyrics!.toLrc();
    return result.unsyncedLyrics?.text ?? '';
  }

  /// Rattache les mots d'un candidat aux lignes du fichier, sans toucher
  /// au texte des lignes : les mots sont ré-ancrés sur les timestamps du
  /// fichier, ligne par ligne, par texte plié identique. La conversion est
  /// invariante par translation — un candidat d'un autre enregistrement,
  /// décalé de quelques secondes, donne les mêmes mots — et les écarts
  /// résiduels sont bornés par la ligne (clamp / abandon, voir
  /// `_reanchoredWords`).
  ///
  /// Null quand rien ne peut être rattaché en sécurité : textes trop
  /// différents, pas assez de lignes appariées, ou aucun mot conservé.
  /// Une ligne est tout ou rien : un seul mot mal aligné et la ligne
  /// entière reste sans mots — le rendu replierait la ligne en ligne
  /// simple de toute façon si les mots ne recouvraient pas son texte.
  static SyncedLyrics? attachCandidateWords({
    required SyncedLyrics fileLyrics,
    required SyncedLyrics candidateLyrics,
  }) {
    if (fileLyrics.isEmpty || candidateLyrics.isEmpty) return null;
    if (fileLyrics.hasWordTimings) return null;
    if (!candidateLyrics.hasWordTimings) return null;

    // Porte globale : les deux textes doivent être la même version.
    if (_textSimilarity(fileLyrics.toLrc(), candidateLyrics.toLrc()) <
        kWordsAttachMinSimilarity) {
      return null;
    }

    final fileLines = fileLyrics.lines;
    final candidateLines = candidateLyrics.lines;
    String fold(String text) => normalizeForConfidence(text);

    // Porte de couverture : assez de lignes du fichier doivent avoir
    // une jumelle à l'identique chez le candidat.
    final candidateTexts = {
      for (final line in candidateLines) fold(line.text),
    };
    final matched = fileLines
        .where((line) => candidateTexts.contains(fold(line.text)))
        .length;
    if (matched / fileLines.length < kWordsAttachMinLineMatch) {
      return null;
    }

    // Appariement dans l'ordre : la k-ième occurrence d'un texte dans le
    // fichier va avec la k-ième occurrence du même texte chez le candidat.
    final candidateByText = <String, List<int>>{};
    for (var i = 0; i < candidateLines.length; i++) {
      (candidateByText[fold(candidateLines[i].text)] ??= []).add(i);
    }
    final taken = <String, int>{};
    final pairs = <({int fileIndex, int candidateIndex})>[];
    for (var i = 0; i < fileLines.length; i++) {
      final key = fold(fileLines[i].text);
      final indexes = candidateByText[key];
      if (indexes == null) continue;
      final used = taken[key] ?? 0;
      if (used >= indexes.length) continue;
      taken[key] = used + 1;
      pairs.add((fileIndex: i, candidateIndex: indexes[used]));
    }

    // Garde-fou sur les décalages : une ligne appariée dont le décalage
    // s'écarte trop du décalage médian est une ligne d'un autre
    // découpage, pas la même ligne décalée.
    final gaps = <int>[];
    for (final pair in pairs) {
      final gap = _pairGap(
        fileLines[pair.fileIndex],
        candidateLines[pair.candidateIndex],
      );
      if (gap != null) gaps.add(gap);
    }
    var usablePairs = pairs;
    if (gaps.length >= 3) {
      final sorted = List<int>.of(gaps)..sort();
      final median = sorted[sorted.length ~/ 2];
      usablePairs = <({int fileIndex, int candidateIndex})>[];
      for (final pair in pairs) {
        final gap = _pairGap(
          fileLines[pair.fileIndex],
          candidateLines[pair.candidateIndex],
        );
        if (gap != null &&
            (gap - median).abs() <=
                kWordsAttachPairTolerance.inMilliseconds) {
          usablePairs.add(pair);
        }
      }
    }
    final pairByFileIndex = <int, int>{
      for (final pair in usablePairs)
        pair.fileIndex: pair.candidateIndex,
    };

    var attached = 0;
    final updated = <LyricLine>[];
    for (var i = 0; i < fileLines.length; i++) {
      final fileLine = fileLines[i];
      final candidateIndex = pairByFileIndex[i];
      if (candidateIndex == null) {
        updated.add(fileLine);
        continue;
      }
      final candidateLine = candidateLines[candidateIndex];
      final fileSpan = i + 1 < fileLines.length
          ? _spanBetween(fileLine, fileLines[i + 1])
          : null;
      final candidateSpan = candidateIndex + 1 < candidateLines.length
          ? _spanBetween(candidateLine, candidateLines[candidateIndex + 1])
          : null;
      final words = _reanchoredWords(
        fileLine: fileLine,
        candidateLine: candidateLine,
        fileSpan: fileSpan,
        candidateSpan: candidateSpan,
      );
      if (words == null) {
        updated.add(fileLine);
        continue;
      }
      attached += words.length;
      updated.add(fileLine.copyWith(words: words));
    }
    if (attached == 0) return null;
    return SyncedLyrics(updated);
  }

  /// Décalage en ms entre une ligne du fichier et sa jumelle candidate,
  /// ou null quand l'une des deux n'a pas de timestamp.
  static int? _pairGap(LyricLine fileLine, LyricLine candidateLine) {
    final fileStart = fileLine.timestamp;
    final candidateStart = candidateLine.timestamp;
    if (fileStart == null || candidateStart == null) return null;
    return fileStart.inMilliseconds - candidateStart.inMilliseconds;
  }

  /// Durée d'une ligne : jusqu'à la ligne suivante, ou null quand elle
  /// est inconnue (dernière ligne, timestamp manquant ou incohérent).
  static Duration? _spanBetween(LyricLine a, LyricLine b) {
    final start = a.timestamp;
    final end = b.timestamp;
    if (start == null || end == null) return null;
    final span = end - start;
    return span.isNegative ? null : span;
  }

  /// Les mots de [candidateLine] ré-ancrés sur [fileLine] : chaque mot
  /// garde son décalage dans la ligne, appliqué au timestamp du fichier.
  /// Null quand la ligne ne peut pas être rattachée en sécurité — un seul
  /// mot mal aligné et c'est toute la ligne qui reste sans mots.
  static List<LyricWord>? _reanchoredWords({
    required LyricLine fileLine,
    required LyricLine candidateLine,
    required Duration? fileSpan,
    required Duration? candidateSpan,
  }) {
    final fileStart = fileLine.timestamp;
    final candidateStart = candidateLine.timestamp;
    if (fileStart == null || candidateStart == null) return null;
    if (candidateLine.words.isEmpty) return null;
    final span = fileSpan ?? candidateSpan;
    final words = <LyricWord>[];
    for (final word in candidateLine.words) {
      var offset = word.start - candidateStart;
      if (offset < -kWordsAttachMaxEarly) return null;
      if (offset.isNegative) offset = Duration.zero;
      if (span != null && offset > span + kWordsAttachMaxOverrun) {
        return null;
      }
      var duration = word.duration;
      if (span != null) {
        final maxEnd = span + kWordsAttachMaxOverrun;
        if (offset + duration > maxEnd) {
          duration = maxEnd - offset;
          if (duration <= Duration.zero) return null;
        }
      }
      words.add(
        LyricWord(
          start: fileStart + offset,
          duration: duration,
          text: word.text,
          isBackground: word.isBackground,
        ),
      );
    }
    return words.isEmpty ? null : words;
  }

  /// Similarité de deux textes de paroles, après pliage, en Dice sur
  /// les lignes : 1,0 = identiques. Les lignes sont assez distinctives
  /// pour qu'un faux positif soit rare.
  static double _textSimilarity(String a, String b) {
    final linesA = _foldedLines(a);
    final linesB = _foldedLines(b);
    if (linesA.isEmpty && linesB.isEmpty) return 1.0;
    if (linesA.isEmpty || linesB.isEmpty) return 0.0;
    final counts = <String, int>{};
    for (final line in linesA) {
      counts[line] = (counts[line] ?? 0) + 1;
    }
    var common = 0;
    for (final line in linesB) {
      final left = counts[line] ?? 0;
      if (left > 0) {
        counts[line] = left - 1;
        common++;
      }
    }
    return 2 * common / (linesA.length + linesB.length);
  }

  static List<String> _foldedLines(String text) => [
    for (final line in text.split('\n'))
      normalizeForConfidence(line.replaceAll(RegExp(r'^\[\d+:[\d.]+]'), '')),
  ].where((line) => line.isNotEmpty).toList();

  void _log(String verdict, Song song, double confidence, String query) {
    DebugLog.instance.info(
      'Paroles IA',
      '$verdict — ${song.title} (${(confidence * 100).round()} %, $query)',
    );
  }
}

/// Le service partagé, câblé sur les providers de l'app.
final aiLyricsFinderProvider = Provider<AiLyricsFinder>((ref) {
  final repository = ref.watch(lyricsRepositoryProvider);
  final provenance = ref.watch(lyricsProvenanceStoreProvider);
  final mismatchStore = ref.watch(lyricsMismatchStoreProvider);
  final backups = ref.watch(tagBackupStoreProvider);
  final changes = ref.watch(tagChangeProvider);
  final settings = ref.watch(aiSettingsProvider).valueOrNull;
  final filenameResolver = ref.watch(aiFilenameResolverProvider);
  final reformulator = AiLyricsReformulator(
    ref.watch(aiFilenameReaderProvider),
  );
  return AiLyricsFinder(
    repository: repository,
    resolver: LyricsQueryResolver(
      readWithAi: settings == null || settings.usable.isEmpty
          ? null
          : (fileName) async {
              final resolution = await filenameResolver.resolve(
                settings: settings,
                fileName: fileName,
              );
              return resolution.guess;
            },
    ),
    provenance: provenance,
    backups: backups,
    mismatchStore: mismatchStore,
    fileChanged: changes.fileChanged,
    reword: settings == null || settings.usable.isEmpty
        ? null
        : (song, tried) => reformulator.reword(
            settings: settings,
            song: song,
            tried: tried,
          ),
  );
});
