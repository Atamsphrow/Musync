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

/// Sent this much ahead of the line: the phone takes a moment to pop the
/// band, and a line shown late is a line missed.
const Duration kScreenOffLead = Duration(milliseconds: 600);

/// Longer than this, the band cuts the line: it is shown in two halves, one
/// after the other.
const int kScreenOffMaxChars = 38;

/// The text for the band at [position] (the lead already added): the line,
/// « ♪ » between lines, or the half of a long line that is due — the first
/// half until midway to the next line, then the second. Pure, for tests.
String screenOffText(SyncedLyrics synced, Duration position) {
  final index = synced.getLineAt(position);
  if (index == null || index < 0 || index >= synced.length) {
    return kInstrumentalMark;
  }
  final text = synced.lines[index].text.trim();
  if (text.isEmpty) return kInstrumentalMark;
  if (text.length <= kScreenOffMaxChars) return text;
  // Split at the space closest to the middle.
  final middle = text.length ~/ 2;
  var cut = -1;
  for (var d = 0; d < middle; d++) {
    if (middle - d > 0 && text[middle - d] == ' ') {
      cut = middle - d;
      break;
    }
    if (middle + d < text.length && text[middle + d] == ' ') {
      cut = middle + d;
      break;
    }
  }
  if (cut <= 0) return text;
  final start = synced.lines[index].timestamp ?? Duration.zero;
  final next = index + 1 < synced.length
      ? synced.lines[index + 1].timestamp ?? start + const Duration(seconds: 4)
      : start + const Duration(seconds: 4);
  final halfway = start + (next - start) ~/ 2;
  return position < halfway
      ? '${text.substring(0, cut).trim()} …'
      : '… ${text.substring(cut).trim()}';
}

/// Started once by the app root.
void startScreenOffLyrics(WidgetRef ref) {
  var screenOff = false;
  var compatible = false;
  Timer? ticker;
  String? shown;
  var slot = 0;

  SyncedLyrics? currentSynced() {
    final song = ref.read(currentSongProvider);
    final pair = ref.read(currentLyricsProvider).valueOrNull;
    return pair?.song?.id == song?.id ? pair?.synced : null;
  }

  void tick() {
    final synced = currentSynced();
    if (synced == null || synced.isEmpty) return;
    final position = ref.read(audioPlayerServiceProvider).position +
        ref.read(lyricsOffsetProvider) +
        kScreenOffLead;
    final text = screenOffText(synced, position);
    // Once per line (or half line): every new one pops the band again.
    if (text == shown) return;
    shown = text;
    slot = 1 - slot;
    unawaited(LockLyricsPlatform.showScreenOffLine(text: text, slot: slot));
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
