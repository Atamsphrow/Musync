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

/// Branche la ligne sur la notification : appelé une fois par la racine de
/// l'app. Chaque changement (option, lecture/pause, morceau, paroles,
/// ligne) recalcule le texte ; la notification n'est redessinée que s'il
/// a changé.
void startNotificationLyricLine(WidgetRef ref) {
  void refresh() {
    final song = ref.read(currentSongProvider);
    final pair = ref.read(currentLyricsProvider).valueOrNull;
    final synced = pair?.song?.id == song?.id ? pair?.synced : null;
    final enabled =
        ref.read(playbackSettingsProvider).lyricsInNotification;
    JustAudioBackground.setSubtitleOverride(
      notificationLyricLine(
        enabled: enabled,
        playing: ref.read(isPlayingProvider),
        synced: synced,
        // Read only while enabled: watching the line otherwise would keep
        // its sampling running for nothing.
        lineIndex: enabled ? ref.read(currentLineIndexProvider).valueOrNull : null,
      ),
    );
  }

  // The line is sampled several times a second while playing: subscribed
  // only while the option is on, so it costs nothing otherwise.
  ProviderSubscription<AsyncValue<int?>>? lineSub;
  void follow(bool enabled) {
    if (enabled && lineSub == null) {
      lineSub = ref.listenManual(
        currentLineIndexProvider,
        (_, _) => refresh(),
      );
    } else if (!enabled && lineSub != null) {
      lineSub!.close();
      lineSub = null;
    }
    refresh();
  }

  ref.listenManual(
    playbackSettingsProvider.select((s) => s.lyricsInNotification),
    (_, enabled) => follow(enabled),
  );
  ref.listenManual(isPlayingProvider, (_, _) => refresh());
  ref.listenManual(currentSongProvider, (_, _) => refresh());
  ref.listenManual(currentLyricsProvider, (_, _) => refresh());
  follow(ref.read(playbackSettingsProvider).lyricsInNotification);
}
