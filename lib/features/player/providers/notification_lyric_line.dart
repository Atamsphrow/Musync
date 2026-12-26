/// La ligne en cours dans la notification de lecture, à la place de
/// l'artiste : elle apparaît alors partout où le système montre cette
/// notification — écran de verrouillage, volet, écran éteint (Always On
/// Display › Infos musique), voiture en Bluetooth, montre.
///
/// Affichage seulement : rien n'est écrit dans les fichiers, et l'artiste
/// reste juste partout dans l'app. Mis à jour à chaque changement de ligne,
/// jamais plus souvent — Android limite la fréquence des mises à jour, donc
/// ligne par ligne, pas mot à mot.
library;

import 'dart:async';

import 'package:musync/core/platform/desktop.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';

/// Ce qu'affiche un passage instrumental (avant la 1re ligne, ou une ligne
/// vide).
const String kInstrumentalMark = '♪';

/// Le texte à la place de l'artiste, ou null pour l'artiste.
///
/// Null quand l'option est coupée, à la pause, et pour un morceau sans
/// paroles synchronisées. Pure, pour les tests.
String? notificationLyricLine({
  required bool enabled,
  required bool playing,
  required SyncedLyrics? synced,
  required int? lineIndex,
}) {
  if (!enabled || !playing || synced == null || synced.isEmpty) return null;
  if (lineIndex == null || lineIndex < 0 || lineIndex >= synced.length) {
    return kInstrumentalMark;
  }
  final text = synced.lines[lineIndex].text.trim();
  return text.isEmpty ? kInstrumentalMark : text;
}

/// How often the notification's line is checked. The notification itself
/// is redrawn only when the line changes; checking a few times a second is
/// enough for a line-by-line display, and costs next to nothing in the
/// background — unlike the lyrics view's 16 ms sampling.
const Duration kNotificationLineTick = Duration(milliseconds: 400);

/// Branche la ligne sur la notification : appelé une fois par la racine de
/// l'app. Son propre minuteur, actif seulement quand l'option est activée,
/// que la lecture tourne et que le morceau a des paroles synchronisées.
void startNotificationLyricLine(WidgetRef ref) {
  if (isDesktop) return;
  Timer? ticker;

  SyncedLyrics? currentSynced() {
    final song = ref.read(currentSongProvider);
    final pair = ref.read(currentLyricsProvider).valueOrNull;
    return pair?.song?.id == song?.id ? pair?.synced : null;
  }

  void show() {
    final synced = currentSynced();
    final enabled = ref.read(playbackSettingsProvider).lyricsInNotification;
    final playing = ref.read(isPlayingProvider);
    int? index;
    if (enabled && playing && synced != null && synced.isNotEmpty) {
      final position = ref.read(audioPlayerServiceProvider).position +
          ref.read(lyricsOffsetProvider);
      index = synced.getLineAt(position);
    }
    JustAudioBackground.setSubtitleOverride(
      notificationLyricLine(
        enabled: enabled,
        playing: playing,
        synced: synced,
        lineIndex: index,
      ),
    );
  }

  void refresh() {
    final synced = currentSynced();
    final run = ref.read(playbackSettingsProvider).lyricsInNotification &&
        ref.read(isPlayingProvider) &&
        synced != null &&
        synced.isNotEmpty;
    if (run && ticker == null) {
      ticker = Timer.periodic(kNotificationLineTick, (_) => show());
    } else if (!run) {
      ticker?.cancel();
      ticker = null;
    }
    show();
  }

  ref.listenManual(
    playbackSettingsProvider.select((s) => s.lyricsInNotification),
    (_, _) => refresh(),
  );
  ref.listenManual(isPlayingProvider, (_, _) => refresh());
  ref.listenManual(currentSongProvider, (_, _) => refresh());
  ref.listenManual(currentLyricsProvider, (_, _) => refresh());
  refresh();
}
