/// PC : la section « Dossiers de musique » de Paramètres › Bibliothèque, et
/// l'ajout d'un dossier partagé avec la bibliothèque vide.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/library/providers/music_folders_provider.dart';

/// Picks a folder and scans it, saying so when it could not be done.
Future<void> addMusicFolder(BuildContext context, WidgetRef ref) =>
    _change(context, () => pickMusicFolder(ref));

Future<void> _change(
  BuildContext context,
  Future<void> Function() change,
) async {
  try {
    await change();
  } on Exception catch (error, stack) {
    DebugLog.instance.error(
      'Bibliothèque',
      'Dossiers de musique non modifiés',
      error: error,
      stackTrace: stack,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showOnly(
      const SnackBar(
        content: Text(
          'Dossiers non modifiés. Le détail est dans Paramètres › Journal.',
        ),
      ),
    );
  }
}

class MusicFoldersSection extends ConsumerWidget {
  const MusicFoldersSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final folders = ref.watch(musicFoldersProvider);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
          child: Text(
            'Dossiers de musique',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
        for (final folder in folders.valueOrNull ?? const <String>[])
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(folder),
            trailing: IconButton(
              icon: const Icon(Icons.close),
              tooltip: 'Retirer de la bibliothèque (les fichiers restent)',
              onPressed: () => _change(
                context,
                () => ref.read(musicFoldersProvider.notifier).remove(folder),
              ),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.create_new_folder_outlined),
          title: const Text('Ajouter un dossier de musique'),
          onTap: () => addMusicFolder(context, ref),
        ),
      ],
    );
  }
}
