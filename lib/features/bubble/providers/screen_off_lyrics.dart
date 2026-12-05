/// « Paroles partout », écran éteint : la ligne en cours en notification
/// contextuelle, que le téléphone affiche dans une bande en haut de l'écran
/// éteint (Samsung : Edge lighting ; ailleurs, l'affichage d'ambiance) — le
/// reste de l'écran reste noir.
///
/// Seulement quand l'écran est éteint, pendant la lecture d'un morceau à
/// paroles synchronisées, avec « Paroles partout » actif, et sur un
/// téléphone qui sait l'afficher. Une seule notification, remplacée à
/// chaque ligne ; retirée dès que l'écran se rallume ou que ça s'arrête.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/bubble/providers/lyrics_everywhere.dart';
import 'package:musync/features/lock_lyrics/lock_lyrics_platform.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/notification_lyric_line.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';

/// Whether this phone can show a notification on its screen-off display:
/// a Samsung (Edge lighting), or a phone whose always-on display is on.
Future<bool> screenOffLyricsCompatible() async =>
    await LockLyricsPlatform.isSamsung() ||
    await LockLyricsPlatform.alwaysOnDisplay() == true;

/// Pure: whether the screen-off line should run now.
bool screenOffLyricsShouldRun({
  required bool compatible,
  required bool everywhere,
  required bool screenOff,
  required bool playing,
  required SyncedLyrics? synced,
}) =>
    compatible &&
    everywhere &&
    screenOff &&
    playing &&
    synced != null &&
    synced.isNotEmpty;

/// Started once by the app root.
void startScreenOffLyrics(WidgetRef ref) {
  var screenOff = false;
  var compatible = false;
  Timer? ticker;
  String? shown;

  SyncedLyrics? currentSynced() {
    final song = ref.read(currentSongProvider);
    final pair = ref.read(currentLyricsProvider).valueOrNull;
    return pair?.song?.id == song?.id ? pair?.synced : null;
  }

  void tick() {
    final synced = currentSynced();
    if (synced == null || synced.isEmpty) return;
    final position = ref.read(audioPlayerServiceProvider).position +
        ref.read(lyricsOffsetProvider);
    final text = notificationLyricLine(
      enabled: true,
      playing: true,
      synced: synced,
      lineIndex: synced.getLineAt(position),
    );
    // Once per line: every replacement pops the band again.
    if (text == null || text == shown) return;
    shown = text;
    unawaited(
      LockLyricsPlatform.showScreenOffLine(
        title: ref.read(currentSongProvider)?.title ?? '',
        text: text,
      ),
    );
  }

  void refresh() {
    final run = screenOffLyricsShouldRun(
      compatible: compatible,
      everywhere: ref.read(lyricsEverywhereActiveProvider),
      screenOff: screenOff,
      playing: ref.read(isPlayingProvider),
      synced: currentSynced(),
    );
    if (run) {
      ticker ??= Timer.periodic(kNotificationLineTick, (_) => tick());
      tick();
    } else if (ticker != null || shown != null) {
      ticker?.cancel();
      ticker = null;
      shown = null;
      unawaited(LockLyricsPlatform.cancelScreenOffLine());
    }
  }

  LockLyricsPlatform.screenOn.listen((on) {
    screenOff = !on;
    refresh();
  });
  ref.listenManual(lyricsEverywhereActiveProvider, (_, _) => refresh());
  ref.listenManual(isPlayingProvider, (_, _) => refresh());
  ref.listenManual(currentSongProvider, (_, _) {
    shown = null;
    refresh();
  });
  ref.listenManual(currentLyricsProvider, (_, _) => refresh());
  unawaited(() async {
    compatible = await screenOffLyricsCompatible();
    screenOff = !await LockLyricsPlatform.isInteractive();
    refresh();
  }());
}
