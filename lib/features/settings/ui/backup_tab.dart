/// Settings › Historique: every write Musync has made, and the way back.
///
/// The snackbar's "Annuler" catches the mistake you notice at once. This is for
/// the one you notice the next day — the wrong lyric matched to a track you
/// weren't listening to at the time.
library;

import 'package:flutter/material.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:musync/core/id3/safe_tag_writer.dart';
import 'package:musync/core/id3/tag_backup.dart';
import 'package:musync/core/id3/tag_edit_journal.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/services/media_store.dart';
import 'package:musync/features/library/providers/tag_edit_undo.dart';
import 'package:musync/features/lyrics/providers/tag_change_provider.dart';
import 'package:musync/features/settings/providers/backup_provider.dart';

class BackupTab extends ConsumerWidget {
  const BackupTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final backupsAsync = ref.watch(tagBackupsProvider);
    final batches =
        ref.watch(tagEditBatchesProvider).valueOrNull ?? const <TagEditBatch>[];
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return backupsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => const Center(
            child: Text('Impossible de charger l’historique.'),
          ),
      data: (all) {
        // One row per track, showing its newest step; the older ones are
        // reached by undoing again, and counted in the row.
        final steps = <String, int>{};
        for (final b in all) {
          steps[b.filePath] = (steps[b.filePath] ?? 0) + 1;
        }
        final seen = <String>{};
        final backups = [
          for (final b in all)
            if (seen.add(b.filePath)) b,
        ];
        return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    backups.isEmpty && batches.isEmpty
                        ? 'Aucune écriture enregistrée.'
                        : backups.isEmpty
                        ? 'Aucune écriture de paroles enregistrée.'
                        : '${backups.length} morceau(x) restaurable(s), '
                              '${_totalSize(all)}.',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: backups.isEmpty && batches.isEmpty
                      ? null
                      : () => _confirmClear(context, ref),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('Tout oublier'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              itemCount: batches.length + backups.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index < batches.length) {
                  return TagEditBatchTile(
                    key: ValueKey(batches[index].id),
                    batch: batches[index],
                  );
                }
                final backup = backups[index - batches.length];
                return _BackupTile(
                  backup: backup,
                  steps: steps[backup.filePath] ?? 1,
                );
              },
            ),
          ),
        ],
        );
      },
    );
  }

  // Somme TOUTES les étapes, pas seulement la plus récente par piste :
  // `tagBytes` est la taille d'une étape, et le plafond du store somme lui
  // aussi toutes les entrées.
  static String _totalSize(List<TagBackup> backups) {
    final bytes = backups.fold<int>(0, (sum, b) => sum + b.tagBytes);
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} Ko';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} Mo';
  }
}

class _BackupTile extends ConsumerWidget {
  final TagBackup backup;

  /// How many writes of this track can be walked back.
  final int steps;

  const _BackupTile({required this.backup, this.steps = 1});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    return ListTile(
      title: Text(
        backup.displayName,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: textTheme.bodyMedium,
      ),
      subtitle: Text(
        '${_whenText(backup.writtenAt)} · ${(backup.tagBytes / 1024).round()} Ko'
        '${steps > 1 ? ' · $steps étapes' : ''}',
        style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      trailing: IconButton(
        icon: const Icon(Icons.settings_backup_restore),
        tooltip: 'Rétablir le tag précédent',
        onPressed: () => _restore(context, ref, backup),
      ),
    );
  }
}

String _whenText(DateTime time) {
  final local = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.day)}/${two(local.month)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// Un lot de titres ou de pochettes, annulable en entier.
class TagEditBatchTile extends ConsumerStatefulWidget {
  final TagEditBatch batch;

  const TagEditBatchTile({super.key, required this.batch});

  @override
  ConsumerState<TagEditBatchTile> createState() => _TagEditBatchTileState();
}

class _TagEditBatchTileState extends ConsumerState<TagEditBatchTile> {
  /// « 3 / 40 » pendant l'annulation.
  String? _progress;

  Future<void> _undo() async {
    final messenger = ScaffoldMessenger.of(context);
    // Tenu par l'application : quitter l'écran n'arrête pas l'annulation.
    final undo = ref.read(tagEditUndoProvider);
    final count = widget.batch.edits.length;
    final titles = widget.batch.kind == TagEditKind.titles;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          titles
              ? 'Rétablir les anciens titres ?'
              : 'Retirer les pochettes ajoutées ?',
        ),
        content: Text(
          '$count morceau${count > 1 ? 'x' : ''} '
          'du ${_whenText(widget.batch.date)}. Un morceau modifié depuis est '
          'laissé tel quel. L’audio n’est pas touché.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(titles ? 'Rétablir' : 'Retirer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _progress = '…');
    if (!await ensureBatchWriteAccess()) {
      messenger.showOnly(const SnackBar(content: Text(kBatchWriteDenied)));
      if (mounted) setState(() => _progress = null);
      return;
    }
    try {
      final summary = await undo.run(
        widget.batch,
        onProgress: (done, total) {
          if (mounted) setState(() => _progress = '$done / $total');
        },
      );
      messenger.showOnly(SnackBar(content: Text(summary.message)));
    } on Exception catch (error) {
      DebugLog.instance.error(
        'Annulation',
        'Lot non rétabli',
        error: error,
      );
      messenger.showOnly(
        const SnackBar(content: Text('Annulation impossible.')),
      );
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final count = widget.batch.edits.length;
    final titles = widget.batch.kind == TagEditKind.titles;
    return ListTile(
      leading: Icon(
        titles ? Icons.cleaning_services_outlined : Icons.image_outlined,
      ),
      title: Text(
        titles
            ? 'Titres et artistes : $count morceau${count > 1 ? 'x' : ''}'
            : 'Pochettes : $count morceau${count > 1 ? 'x' : ''}',
        style: textTheme.bodyMedium,
      ),
      subtitle: Text(
        _progress ?? _whenText(widget.batch.date),
        style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      trailing: IconButton(
        icon: const Icon(Icons.settings_backup_restore),
        tooltip: 'Rétablir tout le lot',
        onPressed: _progress == null ? _undo : null,
      ),
    );
  }
}

Future<void> _restore(
  BuildContext context,
  WidgetRef ref,
  TagBackup backup,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final store = ref.read(tagBackupStoreProvider);
  // Resolved before the dialogs below, and app-scoped rather than tied to this
  // tab: two confirmations and a file rewrite is plenty of time for someone to
  // leave the Settings screen, and `ref` dies with it.
  final changes = ref.read(tagChangeProvider);

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Rétablir le tag précédent ?'),
      content: Text(
        'Les paroles actuelles de « ${backup.displayName} » seront remplacées '
        'par celles d\'avant l\'écriture du '
        '${_whenText(backup.writtenAt)}.\n\n'
        'L\'audio n\'est pas touché.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Rétablir'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;

  try {
    await store.restore(backup.filePath);
  } on TagRestoreException catch (e) {
    if (!context.mounted) return;
    // A file touched by something else since is the case worth stopping on, and
    // it is also the one where the user may still want to go ahead.
    final force = await _offerForce(context, e.message);
    if (force != true) {
      messenger.showOnly(SnackBar(content: Text(e.message)));
      return;
    }
    try {
      await store.restore(backup.filePath, force: true);
    } on TagRestoreException catch (e2) {
      messenger.showOnly(SnackBar(content: Text(e2.message)));
      return;
    }
  }

  await MediaStore.rescan(backup.filePath);
  changes.fileChanged(backup.filePath);

  // Nom du fichier seulement, jamais le chemin complet : l'arborescence
  // de la bibliothèque n'a rien à faire dans le journal.
  DebugLog.instance.info('Annulation', 'Tag restauré : ${backup.displayName}');
  messenger.showOnly(const SnackBar(content: Text('Tag précédent rétabli.')));
}

/// Asked only when the file has moved on since Musync wrote it.
Future<bool?> _offerForce(BuildContext context, String reason) async {
  if (!context.mounted) return false;
  // Anything other than the "changed since" guard is not something forcing
  // would fix.
  if (!reason.contains('modifié depuis')) return false;

  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Le fichier a changé'),
      content: Text(
        '$reason\n\nRétablir quand même remplacera aussi ce qui a été fait '
        'entre-temps.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Ne rien faire'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Rétablir quand même'),
        ),
      ],
    ),
  );
}

Future<void> _confirmClear(BuildContext context, WidgetRef ref) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Tout oublier ?'),
      content: const Text(
        'Les sauvegardes seront supprimées. Les paroles, titres et pochettes '
        'déjà écrits dans vos fichiers ne changent pas — vous perdez seulement la possibilité de '
        'revenir en arrière.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Tout oublier'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;

  await ref.read(tagBackupStoreProvider).clear();
  await ref.read(tagEditJournalProvider).clear();
  ref.invalidate(tagBackupsProvider);
  ref.invalidate(tagEditBatchesProvider);
}
