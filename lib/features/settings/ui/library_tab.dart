/// Settings › Bibliothèque : ce que le scan de la bibliothèque doit sauter.
///
/// Dossiers entiers et fichiers individuels, dans deux sections. L'ajout ou
/// le retrait d'une entrée invalide `songListProvider` — le rescan est
/// automatique, le snackbar dit seulement qu'il est en cours.
library;

import 'dart:async' show unawaited;

import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_platform.dart';
import 'package:musync/features/bubble/providers/lyrics_everywhere.dart';
import 'package:musync/features/bubble/providers/bubble_provider.dart';
import 'package:musync/features/library/ui/cover_art_screen.dart';
import 'package:musync/features/settings/data/playback_settings.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';
import 'package:musync/features/library/ui/tag_cleanup_screen.dart';

import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/library/data/excluded_dirs_store.dart';
import 'package:musync/features/settings/providers/excluded_dirs_provider.dart';
import 'package:musync/features/settings/providers/excluded_files_provider.dart';

class LibraryTab extends ConsumerWidget {
  const LibraryTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dirsAsync = ref.watch(excludedDirsProvider);
    final filesAsync = ref.watch(excludedFilesProvider);

    return Scaffold(
      body: switch ((dirsAsync, filesAsync)) {
        (AsyncData(:final value), AsyncData(value: final files)) => ListView(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
              children: [
                if (Platform.isIOS) const _IosImportHelp(),
                const _SectionHeader(title: 'Lecture'),
                const _TrackFadeSetting(),
                const _NotificationLineSetting(),
                const _LockLyricsSettings(),
                const SizedBox(height: 4),
                const _SectionHeader(title: 'Entretien'),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: const Text('Nettoyer titres et artistes'),
                  subtitle: const Text(
                    'Retirer « (Official Video) », « (256k) »… et '
                    'retrouver l’artiste — à valider avant d’écrire',
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const TagCleanupScreen(),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.image_search_outlined),
                  title: const Text('Pochettes manquantes'),
                  subtitle: const Text(
                    'Chercher en ligne (Deezer, iTunes) la pochette des '
                    'morceaux qui n’en ont pas — à valider avant d’intégrer',
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const CoverArtScreen(),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                const _SectionHeader(title: 'Dossiers exclus'),
                if (value.isEmpty)
                  const _EmptyLine(text: 'Aucun dossier exclu.')
                else
                  for (final dir in value) _ExcludedDirTile(path: dir),
                const SizedBox(height: 4),
                const _SectionHeader(title: 'Fichiers exclus'),
                if (files.isEmpty)
                  const _EmptyLine(text: 'Aucun fichier exclu.')
                else
                  for (final file in files) _ExcludedFileTile(path: file),
              ],
            ),
        // A failed load is not a load in progress: without this branch
        // the fallback spinner below would run forever, with no message
        // and no way back.
        (AsyncError(:final error), _) || (_, AsyncError(:final error)) =>
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Exclusions illisibles : $error',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () {
                        ref.invalidate(excludedDirsProvider);
                        ref.invalidate(excludedFilesProvider);
                      },
                      child: const Text('Réessayer'),
                    ),
                  ],
                ),
              ),
            ),
        _ => const Center(child: CircularProgressIndicator()),
      },
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addDirectory(context, ref),
        icon: const Icon(Icons.create_new_folder_outlined),
        label: const Text('Ajouter un dossier'),
      ),
    );
  }
}

/// iOS : explique comment remplir la bibliothèque depuis l'app Fichiers.
///
/// Sur iPhone il n'y a pas de dossier Musique partagé : les morceaux vivent
/// dans le dossier Documents de l'app, que le partage de fichiers iTunes
/// rend visible dans l'app Fichiers (onglet « Sur mon iPhone » › Musync).
class _IosImportHelp extends StatelessWidget {
  const _IosImportHelp();

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'Pour ajouter de la musique sur iPhone : ouvre l\u2019app Fichiers, '
          'va dans « Sur mon iPhone » › Musync, et copies-y tes fichiers '
          'audio (MP3, M4A\u2026). Reviens ici et tire la bibliothèque vers '
          'le bas pour les voir appara\u00eetre.',
          style: textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
      child: Text(
        title,
        style: textTheme.titleSmall?.copyWith(color: scheme.primary),
      ),
    );
  }
}

class _EmptyLine extends StatelessWidget {
  final String text;

  const _EmptyLine({required this.text});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Text(
        text,
        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }
}

class _ExcludedDirTile extends ConsumerWidget {
  final String path;

  const _ExcludedDirTile({required this.path});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const Icon(Icons.folder_off_outlined),
      title: Text(path, maxLines: 1, overflow: TextOverflow.fade),
      trailing: IconButton(
        icon: const Icon(Icons.delete_outline),
        tooltip: 'Retirer l\'exclusion',
        onPressed: () => _confirmRemove(context, ref, path, isFile: false),
      ),
    );
  }
}

class _ExcludedFileTile extends ConsumerWidget {
  final String path;

  const _ExcludedFileTile({required this.path});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: const Icon(Icons.audio_file_outlined),
      title: Text(path, maxLines: 1, overflow: TextOverflow.fade),
      trailing: IconButton(
        icon: const Icon(Icons.delete_outline),
        tooltip: 'Retirer l\'exclusion',
        onPressed: () => _confirmRemove(context, ref, path, isFile: true),
      ),
    );
  }
}
/// Picks a folder, persisting it through [ExcludedDirsNotifier].
///
/// `getDirectoryPath` throws on a platform failure rather than returning
/// null, which a folder dialog can do on some devices — hence the manual
/// entry fallback rather than a bare try/catch that swallows it.
Future<void> _addDirectory(BuildContext context, WidgetRef ref) async {
  String? chosen;
  try {
    chosen = await FilePicker.getDirectoryPath(
      dialogTitle: 'Dossier à exclure',
    );
  } catch (_) {
    // Platform picker unavailable: let the user type or paste the path.
    chosen = null;
    if (context.mounted) {
      chosen = await _askForPath(context);
    }
  }
  if (chosen == null) return;
  if (!context.mounted) return;

  final dir = ExcludedDirsStore.normalise(chosen);
  if (dir.isEmpty) return;

  final messenger = ScaffoldMessenger.of(context);
  final current =
      ref.read(excludedDirsProvider).valueOrNull ?? const <String>[];
  if (ExcludedDirsStore.isExcluded(dir, current)) {
    messenger.showOnly(const SnackBar(content: Text('Dossier déjà exclu.')));
    return;
  }

  await ref.read(excludedDirsProvider.notifier).add(dir);
  if (!context.mounted) return;
  messenger.showOnly(
    const SnackBar(
      content: Text('Dossiers exclus mis à jour — rescan en cours.'),
    ),
  );
}

Future<void> _confirmRemove(
  BuildContext context,
  WidgetRef ref,
  String path, {
  required bool isFile,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Retirer l\'exclusion ?'),
      content: Text('« $path » sera de nouveau analysé lors du prochain scan.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Retirer'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  // Before the ref.read below: the mounted check that used to sit
  // after it comes too late — using ref on a disposed widget throws.
  if (!context.mounted) return;

  if (isFile) {
    await ref.read(excludedFilesProvider.notifier).remove(path);
  } else {
    await ref.read(excludedDirsProvider.notifier).remove(path);
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showOnly(
    SnackBar(
      content: Text(
        isFile
            ? 'Fichiers exclus mis à jour — rescan en cours.'
            : 'Dossiers exclus mis à jour — rescan en cours.',
      ),
    ),
  );
}

/// Manual entry fallback when the folder picker is unusable on this device.
Future<String?> _askForPath(BuildContext context) async {
  final controller = TextEditingController();
  // The controller belongs to the dialog's field, which stays mounted
  // while the pop animation runs: disposing it the moment showDialog
  // completes (in a finally) can kill a field that is still on screen.
  // It is disposed once the animation is over instead.
  final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ajouter un dossier'),
        content: TextField(
          controller: controller,
          autofocus: true,
          autocorrect: false,
          keyboardType: TextInputType.text,
          onSubmitted: (_) => Navigator.pop(
            context,
            controller.text.trim().isEmpty ? null : controller.text.trim(),
          ),
          decoration: InputDecoration(
            labelText: 'Chemin du dossier',
            // The manual fallback is reachable on iOS too (the picker
            // is desktop-only there), where an Android storage path
            // does not exist: show a folder name instead.
            hintText: Platform.isIOS
                ? 'MonDossier'
                : '/storage/emulated/0/MonDossier',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              context,
              controller.text.trim().isEmpty ? null : controller.text.trim(),
            ),
            child: const Text('Ajouter'),
          ),
        ],
      ),
    );
  unawaited(
    Future.delayed(
      const Duration(milliseconds: 350),
      controller.dispose,
    ),
  );
  return result;
}

/// « Fondu entre morceaux » : de 0 (désactivé) à 12 s.
class _TrackFadeSetting extends ConsumerWidget {
  const _TrackFadeSetting();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seconds = ref.watch(
      playbackSettingsProvider.select((s) => s.trackFadeSeconds),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: const Icon(Icons.graphic_eq),
            title: const Text('Fondu entre morceaux'),
            subtitle: Text(
              seconds == 0
                  ? 'Désactivé — les morceaux s’enchaînent sans blanc'
                  : 'La fin descend et le suivant monte sur $seconds s',
            ),
          ),
          Slider(
            value: seconds.toDouble(),
            max: PlaybackSettings.maxTrackFadeSeconds.toDouble(),
            divisions: PlaybackSettings.maxTrackFadeSeconds,
            label: seconds == 0 ? 'Désactivé' : '$seconds s',
            semanticFormatterCallback: (v) =>
                v == 0 ? 'Désactivé' : '${v.round()} secondes',
            onChanged: (v) => ref
                .read(playbackSettingsProvider.notifier)
                .setTrackFade(v.round()),
          ),
        ],
      ),
    );
  }
}

/// « Paroles partout » : the same switch as the player's button, with what
/// it covers on this very phone.
class _NotificationLineSetting extends ConsumerStatefulWidget {
  const _NotificationLineSetting();

  @override
  ConsumerState<_NotificationLineSetting> createState() =>
      _NotificationLineSettingState();
}

class _NotificationLineSettingState
    extends ConsumerState<_NotificationLineSetting> {
  bool? _bubbleAllowed;
  bool? _alwaysOn;
  bool? _samsung;

  @override
  void initState() {
    super.initState();
    unawaited(_probe());
  }

  Future<void> _probe() async {
    final bubble =
        await ref.read(lyricsBubbleProvider.notifier).permissionGranted();
    final aod = await LockLyricsPlatform.alwaysOnDisplay();
    final samsung = await LockLyricsPlatform.isSamsung();
    if (mounted) {
      setState(() {
        _samsung = samsung;
        _bubbleAllowed = bubble;
        _alwaysOn = aod;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(lyricsEverywhereActiveProvider);
    final covers = [
      'écran de verrouillage',
      if (_alwaysOn == true || _samsung == true) 'écran éteint',
      if (_bubbleAllowed == true) 'bulle par-dessus les autres applis',
    ];
    final missing = [
      if (_bubbleAllowed == false)
        'bulle : autorisez « Afficher par-dessus les autres applications »',
      if (_alwaysOn == false && _samsung != true)
        'écran éteint : activez l’affichage permanent (Always On Display)',
    ];
    final screenOffPossible = _alwaysOn == true || _samsung == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        _everywhereSwitch(active, covers, missing),
        if (screenOffPossible)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              onPressed: () =>
                  unawaited(LockLyricsPlatform.openScreenOffSettings()),
              icon: const Icon(Icons.settings_outlined, size: 18),
              label: const Text('Réglages de l’écran éteint'),
            ),
          ),
      ],
    );
  }

  Widget _everywhereSwitch(
    bool active,
    List<String> covers,
    List<String> missing,
  ) {
    return SwitchListTile(
      secondary: const Icon(Icons.picture_in_picture_alt_outlined),
      title: const Text(kLyricsEverywhereName),
      subtitle: Text(
        'Le bouton du lecteur et de la notification. Sur ce téléphone : '
        '${covers.join(', ')}.'
        '${missing.isEmpty ? '' : ' Pas encore : ${missing.join(' ; ')}.'}'
        ' La ligne en cours remplace l’artiste dans la notification : les '
        'applis qui enregistrent vos écoutes (Last.fm…) pourraient la noter.',
      ),
      isThreeLine: true,
      value: active,
      onChanged: (on) async {
        if (on) {
          await offerScreenOffLyrics(context);
          if (!context.mounted) return;
          await startLyricsEverywhere(ref);
        } else {
          await stopLyricsEverywhere(ref);
        }
        await _probe();
      },
    );
  }
}

/// Les réglages de « Veille paroles » (lancée depuis le lecteur ou la
/// notification).
class _LockLyricsSettings extends ConsumerWidget {
  const _LockLyricsSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(playbackSettingsProvider);
    final notifier = ref.read(playbackSettingsProvider.notifier);
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Veille paroles', style: textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(
            'Lecteur › ⋯ Plus › Veille paroles, ou le bouton de la '
            'notification : les paroles en grand sur fond noir, par-dessus '
            'l’écran verrouillé. L’écran reste allumé tant qu’elle est '
            'ouverte.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Text('Luminosité du texte', style: textTheme.bodyMedium),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Faible')),
              ButtonSegment(value: 1, label: Text('Moyenne')),
              ButtonSegment(value: 2, label: Text('Normale')),
            ],
            selected: {settings.lockBrightness},
            showSelectedIcon: false,
            onSelectionChanged: (s) => notifier.update(
              settings.copyWith(lockBrightness: s.first),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Afficher la ligne suivante'),
            value: settings.lockShowNext,
            onChanged: (on) =>
                notifier.update(settings.copyWith(lockShowNext: on)),
          ),
          Text('Fermer après la pause', style: textTheme.bodyMedium),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: [
              for (final m in PlaybackSettings.lockPauseChoices)
                ButtonSegment(value: m, label: Text('$m min')),
            ],
            selected: {settings.lockCloseAfterPauseMinutes},
            showSelectedIcon: false,
            onSelectionChanged: (s) => notifier.update(
              settings.copyWith(lockCloseAfterPauseMinutes: s.first),
            ),
          ),
        ],
      ),
    );
  }
}
