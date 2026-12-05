/// « Paroles partout » : un seul interrupteur (bouton du lecteur et de la
/// notification) pour les paroles hors de Musync — tout ce que ce
/// téléphone permet, et seulement ça :
///
/// - la ligne en cours dans la notification de lecture, toujours : elle
///   apparaît sur l'écran de verrouillage, et sur l'écran éteint quand le
///   téléphone a un affichage permanent (Always On Display, écrans AMOLED) ;
/// - la bulle flottante par-dessus les autres applis, quand Android
///   l'autorise (« afficher par-dessus les autres applis »).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/bubble/providers/screen_off_lyrics.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_platform.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:musync/features/bubble/providers/bubble_provider.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';

/// Le nom, partout où l'interrupteur apparaît.
const String kLyricsEverywhereName = 'Paroles partout';

/// Vrai quand une des parties est active.
final lyricsEverywhereActiveProvider = Provider<bool>(
  (ref) =>
      ref.watch(lyricsBubbleProvider.select((s) => s.active)) ||
      ref.watch(playbackSettingsProvider.select((s) => s.lyricsInNotification)),
);

/// Ce que l'activation a pu allumer.
enum LyricsEverywhereStart {
  /// La ligne de notification et la bulle.
  all,

  /// La ligne de notification seulement : la bulle n'est pas autorisée.
  withoutBubble,

  /// La bulle a échoué pour une autre raison ; la ligne est active.
  bubbleFailed,
}

/// Turns everything on that this phone allows. [askBubblePermission] false
/// (from the notification, where the system page cannot be opened): the
/// bubble starts only when already allowed.
Future<LyricsEverywhereStart> startLyricsEverywhere(
  WidgetRef ref, {
  bool askBubblePermission = true,
}) async {
  final settings = ref.read(playbackSettingsProvider);
  await ref
      .read(playbackSettingsProvider.notifier)
      .update(settings.copyWith(lyricsInNotification: true));
  final bubble = ref.read(lyricsBubbleProvider.notifier);
  if (!askBubblePermission && !await bubble.permissionGranted()) {
    return LyricsEverywhereStart.withoutBubble;
  }
  return switch (await bubble.start()) {
    BubbleStart.started => LyricsEverywhereStart.all,
    BubbleStart.permissionDenied => LyricsEverywhereStart.withoutBubble,
    BubbleStart.failed => LyricsEverywhereStart.bubbleFailed,
  };
}

/// Turns every part off.
Future<void> stopLyricsEverywhere(WidgetRef ref) async {
  final settings = ref.read(playbackSettingsProvider);
  await ref
      .read(playbackSettingsProvider.notifier)
      .update(settings.copyWith(lyricsInNotification: false));
  await ref.read(lyricsBubbleProvider.notifier).stop();
}

const String _screenOffAskedKey = 'screen_off_lyrics_asked_v1';

/// The first time « Paroles partout » is turned on, on a phone that can
/// show lyrics on its screen-off display: asks once for the system's
/// permission to pop the line up there. Never on an incompatible phone,
/// never twice.
Future<void> offerScreenOffLyrics(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_screenOffAskedKey) ?? false) return;
  if (!await screenOffLyricsCompatible()) return;
  await prefs.setBool(_screenOffAskedKey, true);
  final samsung = await LockLyricsPlatform.isSamsung();
  if (!context.mounted) return;
  final allow = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.screen_lock_portrait_outlined),
      title: const Text('Paroles sur l’écran éteint'),
      content: Text(
        'Écran éteint, votre téléphone peut afficher la ligne en cours dans '
        'une bande en haut, le reste de l’écran restant noir. Autorisez '
        '« Paroles sur l’écran éteint » à s’afficher en fenêtre '
        'contextuelle.'
        '${samsung ? ' Puis, dans Paramètres › Notifications › Style des '
                  'notifications contextuelles, activez « Afficher même '
                  'lorsque l’écran est éteint ».' : ''}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Plus tard'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Autoriser'),
        ),
      ],
    ),
  );
  if (allow == true) await LockLyricsPlatform.openScreenOffSettings();
}
