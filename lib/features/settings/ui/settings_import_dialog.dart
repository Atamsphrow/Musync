/// The "Importer les paramètres" action of the Settings screen.
///
/// Picks a JSON file written by the export, shows what it holds, and applies
/// it after confirmation. The settings tabs, the favourites and the listening
/// history reload from disk afterwards, and the bubble picks up its line
/// count straight away.
library;

import 'dart:io';

import 'package:musync/core/platform/desktop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/bubble/providers/bubble_provider.dart';
import 'package:musync/features/library/data/favorites_store.dart';
import 'package:musync/features/library/providers/favorites_provider.dart';
import 'package:musync/features/library/providers/listening_history_provider.dart';
import 'package:musync/features/settings/data/settings_import.dart';
import 'package:musync/features/settings/ui/settings_export_dialog.dart';
import 'package:musync/features/settings/providers/ai_settings_provider.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';
import 'package:musync/features/settings/providers/settings_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Human labels for the files of a bundle.
const Map<String, String> _fileLabels = {
  'playback_settings.json': 'Lecture',
  'lyrics_appearance.json': 'Apparence',
  'ai_providers.json': 'Fournisseurs IA',
  'lyrics_sources.json': 'Sources de paroles',
  kListeningHistoryFile: 'Historique d’écoute',
  kWordTimingsFile: 'Paroles mot à mot',
};

String _tracks(int n) => n == 1 ? '1 morceau' : '$n morceaux';

Future<void> importSettings(BuildContext context) async {
  final chosen = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: ['json'],
    dialogTitle: 'Choisir un export Musync',
  );
  final path = chosen?.path;
  final fileName = chosen?.name ?? 'export.json';
  if (path == null || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  final library = readableLibrary(ProviderScope.containerOf(context));
  // The directory lookups sit inside the try too: on a broken install
  // they can throw (MissingPluginException, PlatformException), and
  // this is called fire-and-forget from the AppBar.
  late final SettingsImporter importer;
  final ImportBundle bundle;
  try {
    importer = SettingsImporter(
      supportDir: await getApplicationSupportDirectory(),
      documentsDir: await appDocumentsDirectory(),
    );
    bundle = await importer.adapt(
      await importer.parse(File(path)),
      library: await library,
      platform: Platform.operatingSystem,
    );
  } on ImportFormatException catch (error) {
    messenger.showOnly(SnackBar(content: Text(error.message)));
    return;
  } catch (error, stack) {
    DebugLog.instance.error(
      'Import',
      'Lecture du fichier impossible',
      error: error,
      stackTrace: stack,
    );
    messenger.showOnly(const SnackBar(content: Text('Fichier illisible.')));
    return;
  }
  if (!context.mounted) return;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => _ImportConfirmDialog(bundle: bundle, fileName: fileName),
  );
  if (confirmed != true || !context.mounted) return;

  try {
    final prefs = await SharedPreferences.getInstance();
    final report = await importer.apply(bundle, prefs);
    if (!context.mounted) return;

    final container = ProviderScope.containerOf(context);
    container
      ..invalidate(lyricsSourcesProvider)
      ..invalidate(aiSettingsProvider)
      ..invalidate(playbackSettingsProvider)
      ..invalidate(lyricsAppearanceProvider)
      // Both reload from what was just written; their notifiers start over
      // instead of saving their old in-memory list on top of it.
      ..invalidate(favoritesProvider)
      ..invalidate(listeningHistoryProvider);
    // A single store instance for the whole app: reloaded, not invalidated,
    // so nobody keeps a stale copy that would save over the imported words.
    container.read(lyricsWordTimingsStoreProvider).reload();
    // The bubble reads its line count at start; applying it live too keeps a
    // visible bubble in sync instead of waiting for its next start.
    final lines = report.appliedPreferences.contains('bubble_lines')
        ? bundle.preferences['bubble_lines']
        : null;
    if (lines is int) {
      await container.read(lyricsBubbleProvider.notifier).setLines(lines);
    }

    messenger.showOnly(
      SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(_summary(report)),
      ),
    );
  } catch (error, stack) {
    DebugLog.instance.error(
      'Import',
      'Application de l\u2019import impossible',
      error: error,
      stackTrace: stack,
    );
    messenger.showOnly(
      const SnackBar(content: Text('Import impossible. Voir le Journal.')),
    );
  }
}

String _summary(ImportReport report) {
  final parts = [
    for (final file in report.appliedFiles) _fileLabels[file] ?? file,
    // The bubble is the phone's: its file may well be read on a PC.
    if (!isDesktop && report.appliedPreferences.contains('bubble_lines'))
      'Bulle flottante',
    if (report.appliedPreferences.contains('last_song_path')) 'Dernier morceau',
    if (report.appliedPreferences.contains(FavoritesStore.prefsKey)) 'Favoris',
  ];
  var text = 'Importé : ${parts.join(', ')}.';
  if (report.tagBackupsRestored > 0) {
    text +=
        ' ${_plural(report.tagBackupsRestored, 'sauvegarde d’historique restaurée', 'sauvegardes d’historique restaurées')}.';
  }
  if (report.tagBackupsSkipped.isNotEmpty) {
    text +=
        ' ${report.tagBackupsSkipped.length} sauvegarde(s) sans contenu ignorée(s).';
  }
  if (report.secretsApplied > 0) {
    text +=
        ' ${_plural(report.secretsApplied, 'clé API appliquée', 'clés API appliquées')}.';
  } else if (report.secretsKept > 0) {
    text += ' Clés API déjà configurées conservées.';
  }
  return text;
}

String _plural(int n, String one, String many) =>
    n == 1 ? '1 $one' : '$n $many';

class _ImportConfirmDialog extends StatelessWidget {
  final ImportBundle bundle;
  final String fileName;

  const _ImportConfirmDialog({required this.bundle, required this.fileName});

  @override
  Widget build(BuildContext context) {
    final history = bundle.tagBackups;
    final elsewhere = bundle.platform != Platform.operatingSystem;
    final favorites = bundle.preferences[FavoritesStore.prefsKey];
    final listens = bundle.files[kListeningHistoryFile];
    final contents = [
      for (final file in bundle.files.keys)
        if (file == kListeningHistoryFile && listens is Map)
          'Historique d’écoute : ${_tracks(listens.length)}'
        else
          _fileLabels[file] ?? file,
      for (final entry in bundle.preferences.entries)
        if (!isDesktop && entry.key == 'bubble_lines')
          'Bulle flottante : ${entry.value} lignes',
      if (bundle.preferences.containsKey('last_song_path')) 'Dernier morceau',
      if (favorites is List) 'Favoris : ${_tracks(favorites.length)}',
      if (history != null)
        'Historique : ${history.entries.length} sauvegarde(s)'
            '${history.skipped.isEmpty ? '' : ' (${history.skipped.length} sans contenu)'}',
    ];
    return AlertDialog(
      title: const Text('Importer les paramètres'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              fileName,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            if (bundle.exportedAt.isNotEmpty)
              Text(
                'Exporté le ${_formatDate(bundle.exportedAt)}'
                '${bundle.version.isNotEmpty ? ' · v${bundle.version}' : ''}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            const SizedBox(height: 8),
            Text('Contenu : ${contents.join(', ')}.'),
            if (bundle.tracksNamed > 0) ...[
              const SizedBox(height: 8),
              Text(
                bundle.tracksFound == bundle.tracksNamed
                    ? 'Morceaux retrouvés ici : tous '
                          '(${bundle.tracksNamed}).'
                    : 'Morceaux retrouvés ici : ${bundle.tracksFound} sur '
                          '${bundle.tracksNamed}. Les favoris manquants '
                          'reviendront quand leurs fichiers seront là.',
              ),
            ],
            if (elsewhere) ...[
              const SizedBox(height: 8),
              const Text(
                'Ce fichier vient d’un autre type d’appareil : les '
                'sauvegardes de tags d’ici sont conservées, et les paroles '
                'mot à mot s’ajoutent aux tiennes.',
              ),
            ],
            if (bundle.ignoredFiles.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Ignoré (non reconnu) : ${bundle.ignoredFiles.join(', ')}.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 8),
            Text(
              bundle.includesSecrets
                  ? 'Le fichier contient des clés API : elles seront appliquées.'
                  : 'Le fichier ne contient pas de clés API : celles déjà '
                        'configurées sont conservées.',
            ),
            const SizedBox(height: 8),
            Text(
              elsewhere
                  ? 'Les réglages actuels seront remplacés ; les favoris et '
                        "l'historique d'écoute aussi, quand le fichier en "
                        'contient.'
                  : 'Les réglages actuels seront remplacés ; les favoris, '
                        "l'historique d'écoute et celui des sauvegardes "
                        'aussi, quand le fichier en contient.',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Importer'),
        ),
      ],
    );
  }
}

String _formatDate(String iso) {
  final dateTime = DateTime.tryParse(iso)?.toLocal();
  if (dateTime == null) return iso;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(dateTime.day)}/${two(dateTime.month)}/${dateTime.year} '
      '${two(dateTime.hour)}:${two(dateTime.minute)}';
}
