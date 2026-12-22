/// Nettoyer les titres et artistes de la bibliothèque : les corrections
/// proposées par les règles (et, sur demande, par l'IA), cochées, modifiables,
/// écrites seulement quand l'utilisateur valide — et annulables ensuite.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/safe_tag_writer.dart';
import 'package:musync/core/id3/tag_edit_journal.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/tag_cleanup.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/tag_edit_undo.dart';
import 'package:musync/features/settings/providers/ai_settings_provider.dart';
import 'package:path/path.dart' as p;

/// Au plus autant de morceaux soumis à l'IA par appui : chaque appel peut
/// prendre plusieurs secondes et consomme du quota.
const int kTagCleanupAiBatch = 30;

class TagCleanupScreen extends ConsumerStatefulWidget {
  final TagCleanupWriter writer;
  final TagCleanupReader reader;

  const TagCleanupScreen({
    super.key,
    this.writer = writeTitleArtist,
    this.reader = readTitleArtist,
  });

  @override
  ConsumerState<TagCleanupScreen> createState() => _TagCleanupScreenState();
}

class _TagCleanupScreenState extends ConsumerState<TagCleanupScreen> {
  List<TagCleanupProposal>? _proposals;
  final Set<String> _checked = {};

  /// Morceaux encore incomplets sans proposition : candidats pour l'IA.
  List<Song> _aiCandidates = const [];
  final Set<String> _askedAi = {};

  /// « 3 / 30 » pendant une passe de l'IA ou une écriture.
  String? _progress;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final songs = await ref.read(songListProvider.future);
    final proposals = <TagCleanupProposal>[];
    final forAi = <Song>[];
    for (final song in songs) {
      final proposal = proposeTagCleanup(song);
      if (proposal != null) {
        proposals.add(proposal);
      } else if (needsAiCleanup(song)) {
        forAi.add(song);
      }
    }
    if (!mounted) return;
    setState(() {
      _proposals = proposals;
      _aiCandidates = forAi;
      _checked
        ..clear()
        ..addAll(proposals.map((p) => p.song.filePath));
    });
  }

  bool get _busy => _progress != null;

  List<Song> get _remainingForAi => [
    for (final s in _aiCandidates)
      if (!_askedAi.contains(s.filePath)) s,
  ];

  Future<void> _askAi() async {
    final messenger = ScaffoldMessenger.of(context);
    final settings = await ref.read(aiSettingsStoreProvider).load();
    if (settings.usable.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Aucun modèle d’IA configuré (Paramètres › IA).'),
        ),
      );
      return;
    }
    final batch = _remainingForAi.take(kTagCleanupAiBatch).toList();
    final resolver = ref.read(aiFilenameResolverProvider);
    var found = 0;
    for (var i = 0; i < batch.length; i++) {
      if (!mounted) return;
      setState(() => _progress = 'IA : ${i + 1} / ${batch.length}');
      final song = batch[i];
      _askedAi.add(song.filePath);
      try {
        final resolution = await resolver.resolve(
          settings: settings,
          fileName: p.basename(song.filePath),
        );
        final guess = resolution.guess;
        if (guess == null) {
          if (resolution.allFailed) break; // every model down: stop here
          continue;
        }
        final proposal = proposalFromAi(song, guess);
        if (proposal == null) continue;
        found++;
        setState(() {
          _proposals = [...?_proposals, proposal];
          _checked.add(song.filePath);
        });
      } on Exception catch (e) {
        DebugLog.instance.info('Tags', 'IA : ${song.filePath} — $e');
      }
    }
    if (!mounted) return;
    setState(() => _progress = null);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          found == 0
              ? 'L’IA n’a rien trouvé de plus.'
              : 'L’IA propose $found correction${found > 1 ? 's' : ''}.',
        ),
      ),
    );
  }

  Future<void> _edit(TagCleanupProposal proposal) async {
    final title = TextEditingController(text: proposal.newTitle);
    final artist = TextEditingController(text: proposal.newArtist);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Modifier la correction'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: title,
              decoration: const InputDecoration(labelText: 'Titre'),
            ),
            TextField(
              controller: artist,
              decoration: const InputDecoration(labelText: 'Artiste'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    final newTitle = title.text;
    final newArtist = artist.text;
    title.dispose();
    artist.dispose();
    if (ok != true || !mounted) return;
    final edited = proposal.copyWith(title: newTitle, artist: newArtist);
    setState(() {
      _proposals = [
        for (final p in _proposals!)
          if (p.song.filePath == proposal.song.filePath) edited else p,
      ];
      if (edited.title == null && edited.artist == null) {
        _checked.remove(proposal.song.filePath);
      }
    });
  }

  Future<void> _apply() async {
    final messenger = ScaffoldMessenger.of(context);
    final chosen = [
      for (final p in _proposals!)
        if (_checked.contains(p.song.filePath) &&
            (p.title != null || p.artist != null))
          p,
    ];
    if (chosen.isEmpty) return;
    if (!await ensureBatchWriteAccess()) {
      messenger.showSnackBar(const SnackBar(content: Text(kBatchWriteDenied)));
      return;
    }
    if (!mounted) return;
    final journal = ref.read(tagEditJournalProvider);
    final undo = ref.read(tagEditUndoProvider);
    final batchId = journal.newBatchId(TagEditKind.titles);
    final done = <String>{};
    var failed = 0;
    for (var i = 0; i < chosen.length; i++) {
      if (!mounted) break;
      setState(() => _progress = 'Écriture : ${i + 1} / ${chosen.length}');
      final proposal = chosen[i];
      // Never written without what it takes to undo it, even days later.
      try {
        final before = await widget.reader(proposal.song);
        await journal.add(
          batchId,
          TagEdit(
            songId: proposal.song.id,
            filePath: proposal.song.filePath,
            // Only the fields that are written are put back; an absent tag
            // goes back to absent (empty string removes the frame).
            oldTitle: proposal.title == null ? null : (before.title ?? ''),
            oldArtist: proposal.artist == null ? null : (before.artist ?? ''),
            newTitle: proposal.title,
            newArtist: proposal.artist,
          ),
        );
      } on Exception catch (e) {
        failed++;
        DebugLog.instance.warning(
          'Tags',
          'Sauvegarde impossible pour ${proposal.song.filePath}, '
              'rien écrit : $e',
        );
        continue;
      }
      final error = await widget.writer(
        proposal.song,
        title: proposal.title,
        artist: proposal.artist,
      );
      if (error != null) {
        failed++;
        DebugLog.instance.warning(
          'Tags',
          'Nettoyage impossible pour ${proposal.song.filePath} : $error',
        );
        await journal.remove(batchId, {proposal.song.filePath});
        continue;
      }
      done.add(proposal.song.filePath);
      undo.refreshCurrent(
        proposal.song,
        title: proposal.newTitle,
        artist: proposal.newArtist,
      );
    }
    undo.batchChanged();
    if (!mounted) return;
    setState(() {
      _progress = null;
      _proposals = [
        for (final p in _proposals!)
          if (!done.contains(p.song.filePath)) p,
      ];
      _checked.removeAll(done);
    });
    final written = done.length;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '$written morceau${written > 1 ? 'x' : ''} corrigé'
          '${written > 1 ? 's' : ''}'
          '${failed > 0 ? ' — $failed échec${failed > 1 ? 's' : ''}' : ''}',
        ),
        action: written == 0
            ? null
            : SnackBarAction(
                label: 'Annuler',
                onPressed: () => _undo(messenger, undo, journal, batchId),
              ),
      ),
    );
  }

  Future<void> _undo(
    ScaffoldMessengerState messenger,
    TagEditUndo undo,
    TagEditJournal journal,
    String batchId,
  ) async {
    final batch = await journal.batch(batchId);
    if (batch == null) return;
    final summary = await undo.run(
      batch,
      titleReader: widget.reader,
      titleWriter: widget.writer,
    );
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(summary.message)));
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final proposals = _proposals;
    final remainingAi = _remainingForAi.length;
    final checkedCount = proposals == null
        ? 0
        : proposals.where((p) => _checked.contains(p.song.filePath)).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nettoyer titres et artistes'),
        actions: [
          if (proposals != null && proposals.isNotEmpty)
            IconButton(
              icon: Icon(
                checkedCount == proposals.length
                    ? Icons.deselect
                    : Icons.select_all,
              ),
              tooltip: checkedCount == proposals.length
                  ? 'Tout décocher'
                  : 'Tout cocher',
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      if (checkedCount == proposals.length) {
                        _checked.clear();
                      } else {
                        _checked.addAll(proposals.map((p) => p.song.filePath));
                      }
                    }),
            ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: proposals == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 96),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    _progress ??
                        (proposals.isEmpty
                            ? 'Aucune correction à proposer.'
                            : '${proposals.length} correction'
                                  '${proposals.length > 1 ? 's' : ''} '
                                  'proposée${proposals.length > 1 ? 's' : ''}. '
                                  'Rien n’est écrit avant « Corriger », et tout reste '
                                  'annulable dans Paramètres › Historique.'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (remainingAi > 0)
                  ListTile(
                    leading: const Icon(Icons.auto_awesome),
                    title: Text(
                      '$remainingAi morceau${remainingAi > 1 ? 'x' : ''} '
                      'sans artiste ou titre lisible',
                    ),
                    subtitle: Text(
                      'Demander à l’IA (par lots de $kTagCleanupAiBatch)',
                    ),
                    onTap: _busy ? null : _askAi,
                  ),
                for (final proposal in proposals)
                  _ProposalTile(
                    proposal: proposal,
                    checked: _checked.contains(proposal.song.filePath),
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _checked.add(proposal.song.filePath);
                            } else {
                              _checked.remove(proposal.song.filePath);
                            }
                          }),
                    onEdit: _busy ? null : () => _edit(proposal),
                  ),
              ],
            ),
      floatingActionButton: checkedCount == 0
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : _apply,
              icon: const Icon(Icons.done_all),
              label: Text('Corriger ($checkedCount)'),
            ),
    );
  }
}

class _ProposalTile extends StatelessWidget {
  final TagCleanupProposal proposal;
  final bool checked;
  final ValueChanged<bool?>? onChanged;
  final VoidCallback? onEdit;

  const _ProposalTile({
    required this.proposal,
    required this.checked,
    required this.onChanged,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return CheckboxListTile(
      value: checked,
      onChanged: onChanged,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(
        '${proposal.newTitle} — ${proposal.newArtist}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        'avant : ${proposal.song.title} — ${proposal.song.artist}'
        '${proposal.fromAi ? '  ·  proposé par l’IA' : ''}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      secondary: IconButton(
        icon: const Icon(Icons.edit_outlined),
        tooltip: 'Modifier',
        onPressed: onEdit,
      ),
    );
  }
}
