import 'package:flutter/material.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/providers/lyrics_provider_interface.dart';
import 'package:musync/features/settings/providers/ai_settings_provider.dart';
import 'package:musync/features/lyrics/data/ai_filename_reader.dart';
import 'package:musync/features/lyrics/data/filename_guess.dart';
import 'package:musync/features/lyrics/data/lyrics_confidence.dart';
import 'package:musync/features/lyrics/data/search_prefill.dart';
import 'package:musync/features/lyrics/data/search_variants.dart';
import 'package:musync/features/lyrics/providers/search_provider.dart';
import 'package:musync/features/lyrics/data/lyrics_align.dart';
import 'package:musync/features/lyrics/ui/embed_lyrics_action.dart';
import 'package:musync/features/lyrics/ui/source_picker_sheet.dart';

/// Le 2e essai automatique (Deviner Artiste/Titre appliqué tout seul)
/// doit-il se déclencher après la 1re recherche ?
///
/// Fonction pure, pour être testée sans écran. Il se déclenche quand la
/// recherche n'a rien donné, OU quand elle a donné des résultats mais
/// aucune parole synchronisée : un fournisseur flou qui trouve du texte
/// brut ne doit pas empêcher les fournisseurs exacts d'être interrogés
/// avec la requête devinée.
///
/// Jamais quand : la recherche a été annulée par le ×, une recherche est
/// en cours, la recherche a échoué, ou les champs ont été modifiés depuis
/// (correction manuelle).
bool shouldAutoRetryWithGuess({
  required bool cancelled,
  required bool loading,
  required bool hasError,
  required bool hasResults,
  required bool hasSyncedResult,
  required bool fieldsChanged,
}) {
  if (cancelled || loading || hasError || fieldsChanged) return false;
  return !hasResults || !hasSyncedResult;
}

/// Recherches lancées seules à l'ouverture, au plus : la première, puis une
/// autre version de la requête si rien de synchronisé n'est venu.
const int kAutoSearchAttempts = 2;

extension on String {
  /// [fallback] when this is empty.
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// L'ordre d'affichage des résultats : mot à mot, puis synchronisés, puis
/// texte seul — et le texte seul n'apparaît que sans aucun synchronisé.
/// Dans chaque groupe, l'ordre de confiance est gardé. Les résultats sous
/// le seuil de proposition (des morceaux probablement autres) passent
/// après les plausibles, dans le même ordre de groupes.
List<LyricsSearchResult> lyricsDisplayOrder(List<LyricsSearchResult> results) {
  final anySynced = results.any((r) => r.hasSyncedLyrics);
  int tier(LyricsSearchResult r) => r.hasWordTimings && r.hasSyncedLyrics
      ? 0
      : r.hasSyncedLyrics
      ? 1
      : 2;
  final kept = [
    for (final (index, r) in results.indexed)
      if (!anySynced || r.hasSyncedLyrics) (index: index, result: r),
  ];
  kept.sort((a, b) {
    final aPlausible =
        a.result.confidence >= LyricsConfidence.proposeConfidence ? 0 : 1;
    final bPlausible =
        b.result.confidence >= LyricsConfidence.proposeConfidence ? 0 : 1;
    if (aPlausible != bPlausible) return aPlausible - bPlausible;
    final byTier = tier(a.result) - tier(b.result);
    return byTier != 0 ? byTier : a.index - b.index;
  });
  return [for (final k in kept) k.result];
}

/// Online lyrics lookup (plan §3.4).
///
/// Seeded from the file's own tags and searched immediately, since that is
/// right most of the time; the fields stay editable for the files whose tags
/// are wrong, which is the case the plan calls out.
class LyricsSearchScreen extends ConsumerStatefulWidget {
  final Song song;

  /// Requête pré-remplie (venue du vérificateur ou de l'assistant IA) :
  /// elle prime sur les tags du morceau.
  final String? initialTitle;

  /// Voir [initialTitle].
  final String? initialArtist;

  const LyricsSearchScreen({
    super.key,
    required this.song,
    this.initialTitle,
    this.initialArtist,
  });

  @override
  ConsumerState<LyricsSearchScreen> createState() => _LyricsSearchScreenState();
}

class _LyricsSearchScreenState extends ConsumerState<LyricsSearchScreen> {
  late final TextEditingController _titleController = TextEditingController(
    text: widget.initialTitle ?? widget.song.title,
  );
  late final TextEditingController _artistController = TextEditingController(
    text: widget.initialArtist ?? widget.song.artist,
  );

  /// True while a model is being asked. It can take a few seconds, and a
  /// button that looks idle invites a second press.
  bool _guessing = false;

  /// What the automatic part is doing or has concluded, under the fields;
  /// null once the user takes over.
  String? _autoNote;

  /// The last full guess (heuristic, completed by the model when one
  /// answered), and which model gave it. The file does not change while the
  /// screen is open: the automatic second attempt after « Deviner » reuses
  /// it instead of asking the model the same question a second time.
  FilenameGuess? _guessed;
  String? _guessedBy;

  /// Whether [_guessed] is final: a model answered, or none is configured.
  /// A guess made while every model failed is the heuristic's alone, and a
  /// later press asks the models again.
  bool _guessSettled = false;

  /// What the file name says, for the ranking (a candidate agreeing with it
  /// on title and artist ranks higher): the full guess once made, the
  /// heuristic until then. Null when the name says nothing.
  FilenameGuess? get _rankingGuess {
    final guess = _guessed ?? FilenameParser.parse(widget.song.filePath);
    return guess.title.trim().isEmpty && guess.artist.trim().isEmpty
        ? null
        : guess;
  }

  /// Incrémenté à chaque recherche lancée « pour de vrai » (écran ouvert,
  /// Rechercher, Entrée, Réessayer). La cascade du 2e essai se souvient de
  /// la valeur de départ et s'arrête dès qu'elle change : une recherche
  /// relancée par l'utilisateur ne doit jamais être suivie d'une variante
  /// de l'ancienne cascade. Les variantes elles-mêmes ne l'incrémentent pas.
  int _cascadeEpoch = 0;

  /// Attente maximale d'une variante de la cascade, toutes sources
  /// confondues. Les fournisseurs retentent en interne (12 s + 1 s + 12 s) :
  /// sans plafond, une variante qui échoue coûte 25 s. Les sources courant
  /// en parallèle, le pire cas mural d'une variante est ce plafond.
  static const Duration _variantMaxWait = Duration(seconds: 12);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _openFlow());
  }

  @override
  void dispose() {
    _titleController.dispose();
    _artistController.dispose();
    super.dispose();
  }

  /// Devine l'artiste et le titre depuis le nom du fichier.
  ///
  /// L'heuristique locale d'abord, toujours (gratuite, sans réseau), puis
  /// l'IA si au moins un fournisseur est configuré et joignable. Retourne
  /// null quand le nom du fichier ne dit rien d'exploitable.
  ///
  /// [silent] coupe les snackbars : utilisé par le 2e essai automatique,
  /// qui ne doit pas bruiter l'écran quand il devine dans le vide.
  ///
  /// Le modèle reçoit aussi le dossier et les tags actuels comme indices
  /// (voir [aiFilenameHints]), et un champ qu'il laisse vide est repris de
  /// l'heuristique (voir [completeGuess]).
  Future<FilenameGuess?> _guessFromFilename({bool silent = false}) async {
    final messenger = ScaffoldMessenger.of(context);
    final cached = _guessed;
    if (cached != null && _guessSettled) return _usable(cached, silent);

    // The heuristic first, always. It costs nothing, needs no network, and is
    // right on the regular shapes — so it is both the answer and the fallback.
    final heuristic = FilenameParser.parse(widget.song.filePath);
    var guess = heuristic;
    var settled = true;
    // Which model answered, or null when the heuristic's answer is the one being
    // shown. Named rather than a bare flag because with a fallback chain the
    // provider that answered is not necessarily the first one configured.
    String? answeredBy;

    final settings = ref.read(aiSettingsProvider).valueOrNull;
    final resolver = ref.read(aiFilenameResolverProvider);
    final statuses = ref.read(aiProviderStatusProvider.notifier);

    if (settings != null && settings.usable.isNotEmpty) {
      setState(() => _guessing = true);
      // Every configured model in turn, stopping at the first that answers.
      // One broken provider no longer takes the feature down with it, and no
      // longer produces a snackbar on every press — the intermediate failures
      // go to the log, and the user hears about it only if none of them work.
      final resolution = await resolver.resolve(
        settings: settings,
        fileName: widget.song.filePath.split(RegExp(r'[/\\]')).last,
        hints: aiFilenameHints(
          filePath: widget.song.filePath,
          title: widget.song.title,
          artist: widget.song.artist,
          album: widget.song.album,
        ),
      );
      if (!mounted) return null;
      // Feeds the per-provider indicators in Paramètres › IA, so the answer to
      // "which of my keys works" lives next to the keys.
      statuses.recordAttempts(resolution.attempts);

      if (resolution.answered) {
        guess = completeGuess(resolution.guess!, heuristic);
        answeredBy = resolution.providerName;
      } else if (resolution.allFailed) {
        settled = false;
      }
      if (resolution.allFailed && !silent) {
        // The heuristic's answer still goes into the fields below; this only
        // says why the model did not get a say.
        messenger.showOnly(
          SnackBar(
            content: Text(
              'Aucun modèle n\'a répondu. Analyse locale utilisée. '
              '${resolution.failureSummary}',
            ),
            duration: const Duration(seconds: 6),
          ),
        );
      }

      if (mounted) setState(() => _guessing = false);
    }

    if (!mounted) return null;

    _guessed = guess;
    _guessedBy = answeredBy;
    _guessSettled = settled;
    return _usable(guess, silent);
  }

  /// [guess], or null — with the message, unless [silent] — when it is
  /// empty.
  FilenameGuess? _usable(FilenameGuess guess, bool silent) {
    if (guess.title.isNotEmpty || guess.artist.isNotEmpty) return guess;
    if (!silent) {
      ScaffoldMessenger.of(context).showOnly(
        const SnackBar(
          content: Text('Le nom du fichier ne dit rien d’exploitable.'),
        ),
      );
    }
    return null;
  }

  /// The guess, as « Deviner Artiste/Titre » promises it: the main artist
  /// and the bare title, no brackets — the heuristic's half included.
  FilenameGuess _bare(FilenameGuess guess) => (
    artist: AiFilenameReader.bareGuessField(guess.artist),
    title: AiFilenameReader.bareGuessField(guess.title),
  );

  /// « Deviner Artiste/Titre » : the fields take the guess, then one search
  /// with them — no automatic retry after it, the user is steering now.
  /// A guess the fields already hold says so instead of searching again.
  Future<void> _fillFromFilename() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final titleBefore = _titleController.text;
    final artistBefore = _artistController.text;
    final raw = await _guessFromFilename();
    if (raw == null || !mounted) return;
    if (_titleController.text != titleBefore ||
        _artistController.text != artistBefore) {
      // Typed while the model was thinking: the user's words win.
      ScaffoldMessenger.of(context).showOnly(
        const SnackBar(
          content: Text('Vous avez modifié les champs : rien n’est remplacé.'),
        ),
      );
      return;
    }
    final guess = _bare(raw);
    final title = guess.title.isNotEmpty ? guess.title : _titleController.text;
    final artist =
        guess.artist.isNotEmpty ? guess.artist : _artistController.text;
    final changed =
        title != _titleController.text || artist != _artistController.text;
    // Said out loud, because the fields may have been right already and the
    // user needs to see that something happened — and where it came from.
    final source = _guessedBy == null ? '' : '$_guessedBy : ';
    ScaffoldMessenger.of(context).showOnly(
      SnackBar(
        content: Text(
          !changed
              ? '${source}les champs disent déjà ce que dit le nom du fichier.'
              : guess.artist.isEmpty
              ? '${source}titre deviné, pas d’artiste dans le nom — '
                    'ajoutez-le si vous le connaissez.'
              : '$source${guess.artist} — ${guess.title}',
        ),
      ),
    );
    if (!changed) return;
    setState(() {
      _titleController.text = title;
      _artistController.text = artist;
    });
    await _manualSearch();
  }

  /// Interrompt la recherche en cours (le × dans le cercle de chargement).
  /// Les résultats déjà arrivés restent affichés : ils sont valides.
  void _cancelSearch() {
    cancelLyricsSearch(ref);
  }

  /// Ce que la page fait seule, une fois, à l'ouverture :
  ///
  /// 1. Deviner Artiste/Titre remplit les champs (l'IA quand un modèle est
  ///    configuré ; sinon l'analyse du nom, qui ne remplace qu'un champ qui
  ///    n'est pas vraiment un nom). Pas quand la page arrive avec sa propre
  ///    requête (vérificateur, assistant).
  /// 2. Recherche avec les champs.
  /// 3. Rien de synchronisé : UN essai automatique de plus
  ///    ([kAutoSearchAttempts] en tout), avec l'autre version de la requête
  ///    (les tags nettoyés, ou une variante) — sans toucher aux champs, une
  ///    ligne dit ce qui est cherché.
  ///
  /// Ensuite tout est manuel : Rechercher (ou la touche du clavier) cherche
  /// exactement les champs, Deviner les remplit puis cherche une fois.
  /// Toucher un champ, Rechercher ou Deviner arrête l'automatique.
  Future<void> _openFlow() async {
    final epoch = ++_cascadeEpoch;
    final tagsTitle = _titleController.text;
    final tagsArtist = _artistController.text;
    final ownQuery = widget.initialTitle != null || widget.initialArtist != null;
    if (!ownQuery) {
      final raw = await _guessFromFilename(silent: true);
      if (!mounted || epoch != _cascadeEpoch) return;
      // Typed while the model was thinking: the fields are the user's now,
      // and so is the search.
      if (_titleController.text != tagsTitle ||
          _artistController.text != tagsArtist) {
        return;
      }
      _applyGuessToFields(raw);
    }

    final firstTitle = _titleController.text;
    final firstArtist = _artistController.text;
    await _runSearch(firstTitle, firstArtist);
    if (!_mayTryAgain(epoch, firstTitle, firstArtist)) return;

    final alternate = _alternateQuery(
      firstTitle: firstTitle,
      firstArtist: firstArtist,
      tagsTitle: tagsTitle,
      tagsArtist: tagsArtist,
    );
    if (alternate == null) {
      _giveUpNote();
      return;
    }
    final partial = ref.read(lyricsSearchResultsProvider);
    setState(() {
      _autoNote =
          'Essai automatique $kAutoSearchAttempts/$kAutoSearchAttempts : '
          '« ${alternate.title} »'
          '${alternate.artist.isEmpty ? '' : ' — ${alternate.artist}'}';
    });
    await _runSearch(
      alternate.title,
      alternate.artist,
      maxWait: _variantMaxWait,
    );
    if (!mounted || epoch != _cascadeEpoch) return;
    final found = ref.read(lyricsSearchResultsProvider);
    // The second try found nothing at all: the first one's plain hits are
    // still better than an empty page.
    if (found.isEmpty &&
        partial.isNotEmpty &&
        !ref.read(lyricsSearchLoadingProvider) &&
        ref.read(lyricsSearchErrorProvider) == null) {
      ref.read(lyricsSearchResultsProvider.notifier).state = partial;
    }
    if (found.any((r) => r.hasSyncedLyrics)) {
      setState(() {
        _autoNote =
            'Trouvé en cherchant « ${alternate.title} »'
            '${alternate.artist.isEmpty ? '' : ' — ${alternate.artist}'}.';
      });
    } else {
      _giveUpNote();
    }
  }

  /// Après les essais automatiques : la suite est entre les mains de
  /// l'utilisateur, et la page le dit.
  void _giveUpNote() {
    if (!mounted) return;
    setState(() {
      _autoNote =
          'Rien de synchronisé après $kAutoSearchAttempts essais '
          'automatiques. Corrigez le titre ou l’artiste, puis Rechercher.';
    });
  }

  /// Deviner Artiste/Titre, appliqué aux champs pour l'ouverture.
  void _applyGuessToFields(FilenameGuess? raw) {
    final answeredByModel = _guessedBy != null;
    if (raw != null && answeredByModel) {
      final guess = _bare(raw);
      if (guess.title.isNotEmpty) _titleController.text = guess.title;
      if (guess.artist.isNotEmpty) _artistController.text = guess.artist;
    } else {
      // No model: the heuristic replaces only what is not really a name —
      // an unknown artist, the whole file name as title, a downloader's
      // decoration. « Bohemian Rhapsody » by Queen stays as it is.
      final heuristic = FilenameParser.parse(widget.song.filePath);
      _titleController.text = AiFilenameReader.bareGuessField(
        prefillTitle(
          _titleController.text,
          filePath: widget.song.filePath,
          guess: heuristic,
        ),
      ).ifEmpty(_titleController.text);
      _artistController.text = AiFilenameReader.bareGuessField(
        prefillArtist(_artistController.text, guess: heuristic),
      ).ifEmpty(_artistController.text);
    }
    setState(() {});
  }

  /// Whether the second automatic try may run: nothing synced came back,
  /// and nobody touched the fields, cancelled, or searched since.
  bool _mayTryAgain(int epoch, String title, String artist) {
    if (!mounted || epoch != _cascadeEpoch) return false;
    final results = ref.read(lyricsSearchResultsProvider);
    return shouldAutoRetryWithGuess(
      cancelled: ref.read(lyricsSearchCancelledProvider),
      loading: ref.read(lyricsSearchLoadingProvider),
      hasError: ref.read(lyricsSearchErrorProvider) != null,
      hasResults: results.isNotEmpty,
      hasSyncedResult: results.any((r) => r.hasSyncedLyrics),
      fieldsChanged:
          _titleController.text != title || _artistController.text != artist,
    );
  }

  /// The other way to ask: the tags, cleaned, when the guess changed them;
  /// else the first variant (see [buildSearchVariants]) that differs.
  ({String title, String artist})? _alternateQuery({
    required String firstTitle,
    required String firstArtist,
    required String tagsTitle,
    required String tagsArtist,
  }) {
    String fold(String v) => v.trim().toLowerCase();
    bool same(String t, String a) =>
        fold(t) == fold(firstTitle) && fold(a) == fold(firstArtist);

    final heuristic = FilenameParser.parse(widget.song.filePath);
    final cleanTitle = AiFilenameReader.bareGuessField(
      prefillTitle(tagsTitle, filePath: widget.song.filePath, guess: heuristic),
    );
    final cleanArtist = AiFilenameReader.bareGuessField(
      prefillArtist(tagsArtist, guess: heuristic),
    );
    if (cleanTitle.isNotEmpty && !same(cleanTitle, cleanArtist)) {
      return (title: cleanTitle, artist: cleanArtist);
    }
    final guess = _guessed ?? heuristic;
    for (final variant in buildSearchVariants(
      usedTitle: firstTitle,
      usedArtist: firstArtist,
      guessTitle: guess.title,
      guessArtist: guess.artist,
      mayBeReversed: _guessedBy == null,
    )) {
      if (variant.title.trim().isEmpty) continue;
      if (!same(variant.title, variant.artist)) {
        return (title: variant.title, artist: variant.artist);
      }
    }
    return null;
  }

  /// Rechercher, la touche Rechercher du clavier, Réessayer : exactement
  /// les champs, une fois, sans rien d'automatique derrière.
  Future<void> _manualSearch() {
    FocusManager.instance.primaryFocus?.unfocus();
    _cascadeEpoch++;
    setState(() => _autoNote = null);
    return _runSearch(
      _titleController.text,
      _artistController.text,
      explicit: true,
    );
  }

  Future<void> _runSearch(
    String title,
    String artist, {
    bool explicit = false,
    Duration? maxWait,
  }) =>
      performLyricsSearch(
        ref,
        title: title,
        artist: artist,
        album: widget.song.album,
        durationMs: widget.song.duration,
        explicit: explicit,
        maxWait: maxWait,
        filenameGuess: _rankingGuess,
      );

  /// Opens the "try another source" sheet for the current query.
  void _openSourcePicker() {
    showSourcePickerSheet(
      context: context,
      title: _titleController.text,
      artist: _artistController.text,
      album: widget.song.album,
      durationMs: widget.song.duration,
      filenameGuess: _rankingGuess,
    );
  }

  @override
  Widget build(BuildContext context) {
    final results = lyricsDisplayOrder(ref.watch(lyricsSearchResultsProvider));
    final isLoading = ref.watch(lyricsSearchLoadingProvider);
    final error = ref.watch(lyricsSearchErrorProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Rechercher des paroles')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              children: [
                _ClearableField(
                  controller: _titleController,
                  label: 'Titre',
                  icon: Icons.music_note,
                  // The keyboard's key searches from either field.
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _manualSearch(),
                ),
                const SizedBox(height: 12),
                _ClearableField(
                  controller: _artistController,
                  label: 'Artiste',
                  icon: Icons.person_outline,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _manualSearch(),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: _guessing ? null : _fillFromFilename,
                    icon: _guessing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_fix_high, size: 18),
                    label: Text(
                      _guessing
                          ? 'Le modèle réfléchit…'
                          : 'Deviner Artiste/Titre',
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: isLoading
                        ? null
                        : _manualSearch,
                    icon: const Icon(Icons.search, size: 18),
                    label: Text(isLoading ? 'Recherche…' : 'Rechercher'),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: isLoading ? null : _openSourcePicker,
                    icon: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('Essayer une autre source'),
                  ),
                ),
                if (_autoNote != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _autoNote!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
          const Divider(),
          Expanded(child: _buildResults(isLoading, error, results)),
        ],
      ),
    );
  }

  Widget _buildResults(
    bool isLoading,
    String? error,
    List<LyricsSearchResult> results,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (isLoading) {
      return Center(
        child: Stack(
          alignment: Alignment.center,
          children: [
            const CircularProgressIndicator(),
            IconButton(
              onPressed: _cancelSearch,
              tooltip: 'Annuler la recherche',
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      );
    }

    if (error != null) {
      return _Message(
        icon: Icons.cloud_off,
        title: 'Recherche impossible',
        message: error,
        action: FilledButton.icon(
          onPressed: _manualSearch,
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Réessayer'),
        ),
      );
    }

    if (results.isEmpty) {
      return const _Message(
        icon: Icons.search_off,
        title: 'Aucun résultat',
        message:
            'Vérifiez le titre et l\'artiste, puis relancez la recherche. '
            'Les tags du fichier sont parfois incomplets.',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: results.length,
      itemBuilder: (context, index) {
        final result = results[index];
        return Card(
          child: ListTile(
            title: Text(
              result.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${result.artist} • ${result.source} • '
              'confiance ${(result.confidence * 100).round()} %',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (result.hasWordTimings) ...[
                  Chip(
                    label: const Text('Mot à mot'),
                    backgroundColor: scheme.tertiaryContainer,
                    labelStyle: textTheme.labelSmall?.copyWith(
                      color: scheme.onTertiaryContainer,
                    ),
                    side: BorderSide.none,
                  ),
                  const SizedBox(width: 6),
                ],
                Chip(
                  label: Text(result.hasSyncedLyrics ? 'Synchro' : 'Texte'),
                  // Synced results are what the app is for, so they are the ones
                  // that get the accent.
                  backgroundColor: result.hasSyncedLyrics
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  labelStyle: textTheme.labelSmall?.copyWith(
                    color: result.hasSyncedLyrics
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                  side: BorderSide.none,
                ),
              ],
            ),
            onTap: () => _preview(result),
          ),
        );
      },
    );
  }

  void _preview(LyricsSearchResult result) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _PreviewSheet(
        result: result,
        onEmbed: () => _embed(sheetContext, result),
      ),
    );
  }

  Future<void> _embed(
    BuildContext sheetContext,
    LyricsSearchResult result,
  ) async {
    // One message, not two.
    //
    // This screen used to show its own confirmation on top of the one
    // `embedLyrics` shows, so picking a result produced two stacked banners
    // saying much the same thing — and the second hid the first's action.
    // The wording is handed over instead; the undo comes with it.
    //
    // The "Ajuster" shortcut that used to live here is the casualty: a snackbar
    // carries one action, and between adjusting timings and undoing a write to
    // the user's own file, the way back matters more. The sync editor is still
    // one tap away from the player.
    final outcome = await embedLyrics(
      context,
      ref,
      filePath: widget.song.filePath,
      synced: result.syncedLyrics,
      unsynced: result.unsyncedLyrics,
      // LyricsPlus and lrc.red time another recording: re-time them to
      // the file's own timings before writing.
      alignToExisting: isOtherRecordingSource(result.source),
      successMessage: result.hasSyncedLyrics
          ? '${result.syncedLyrics!.length} lignes calées enregistrées.'
          : 'Paroles enregistrées dans le fichier.',
    );
    if (outcome != EmbedOutcome.written || !mounted) return;

    if (sheetContext.mounted) Navigator.pop(sheetContext);
    if (!mounted) return;

    Navigator.pop(context);
  }
}

class _PreviewSheet extends StatelessWidget {
  final LyricsSearchResult result;
  final VoidCallback onEmbed;

  const _PreviewSheet({required this.result, required this.onEmbed});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final body = result.hasSyncedLyrics
        ? result.syncedLyrics!.toLrc()
        : (result.unsyncedLyrics?.text ?? '');

    return FractionallySizedBox(
      heightFactor: 0.85,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(result.title, style: textTheme.titleLarge),
                const SizedBox(height: 2),
                Text(
                  '${result.artist}${result.album != null ? ' • ${result.album}' : ''}',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                // Les mêmes pastilles que dans la liste : la feuille
                // n'affichait que le texte LRC (lignes seules), donc un
                // résultat mot à mot y ressemblait trait pour trait à un
                // résultat calé ligne à ligne — alors que les mots sont
                // bien là, et bien enregistrés par le bouton ci-dessous.
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: [
                    if (result.hasWordTimings)
                      Chip(
                        label: const Text('Mot à mot'),
                        backgroundColor: scheme.tertiaryContainer,
                        labelStyle: textTheme.labelSmall?.copyWith(
                          color: scheme.onTertiaryContainer,
                        ),
                        side: BorderSide.none,
                      ),
                    Chip(
                      label:
                          Text(result.hasSyncedLyrics ? 'Synchro' : 'Texte'),
                      backgroundColor: result.hasSyncedLyrics
                          ? scheme.primaryContainer
                          : scheme.surfaceContainerHighest,
                      labelStyle: textTheme.labelSmall?.copyWith(
                        color: result.hasSyncedLyrics
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                      side: BorderSide.none,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: SelectableText(
                body,
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onEmbed,
                icon: const Icon(Icons.download_done, size: 18),
                label: const Text('Enregistrer dans le fichier'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  const _Message({
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    // Scrollable: with the keyboard up, the space under the fields is
    // smaller than the message.
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: scheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(title, style: textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 24), action!],
          ],
        ),
      ),
    );
  }
}

/// A text field with a clear button (plan P6).
///
/// The button appears only once there is something to clear, so an empty form
/// isn't cluttered with two dead crosses. It watches the controller rather than
/// keeping its own copy of the text: one source of truth, and no listener to
/// register and tear down by hand.
class _ClearableField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final IconData icon;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmitted;

  const _ClearableField({
    required this.controller,
    required this.label,
    required this.icon,
    required this.textInputAction,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => TextField(
        controller: controller,
        textInputAction: textInputAction,
        onSubmitted: onSubmitted,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon),
          suffixIcon: value.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: 'Effacer',
                  onPressed: controller.clear,
                ),
        ),
      ),
    );
  }
}
