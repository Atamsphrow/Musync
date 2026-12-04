/// Playback settings the user can adjust, and where they are kept.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:path_provider/path_provider.dart';

@immutable
class PlaybackSettings {
  /// Shifts the lyrics display against the audio, in milliseconds.
  ///
  /// Positive means the lines light up later. **Display only** — it never
  /// reaches a tag, so it cannot be confused with the per-track offset the sync
  /// editor writes (Décaler), and it cannot corrupt anything.
  ///
  /// The residual safety net for T20: after the line-transition fix there
  /// should be nothing left to compensate, but a file whose encoder wrote a
  /// non-standard header, or a device with unusual audio output latency, is not
  /// something the app can measure for itself. Zero by default, because a
  /// non-zero default would be a guess applied to every file.
  final int lyricsOffsetMs;

  /// Fondu entre morceaux, en secondes : la fin d'un morceau descend, le
  /// suivant monte. 0 : désactivé (par défaut).
  final int trackFadeSeconds;

  /// La ligne en cours à la place de l'artiste dans la notification de
  /// lecture (écran de verrouillage, Always On Display, voiture, montre).
  /// Désactivé par défaut : les applis qui enregistrent les écoutes
  /// (Last.fm…) pourraient noter la ligne au lieu de l'artiste.
  final bool lyricsInNotification;

  /// Veille paroles : luminosité du texte, 0 faible, 1 moyenne, 2 normale.
  final int lockBrightness;

  /// Veille paroles : la ligne suivante, en plus petit, sous la ligne en
  /// cours.
  final bool lockShowNext;

  /// Veille paroles : se ferme après tant de minutes de pause (1, 5 ou 10).
  final int lockCloseAfterPauseMinutes;

  const PlaybackSettings({
    this.lyricsOffsetMs = 0,
    this.trackFadeSeconds = 0,
    this.lyricsInNotification = false,
    this.lockBrightness = 1,
    this.lockShowNext = true,
    this.lockCloseAfterPauseMinutes = 5,
  });

  /// Au-delà, le fondu mangerait une part sensible de chaque morceau.
  static const int maxTrackFadeSeconds = 12;

  /// Les choix proposés pour [lockCloseAfterPauseMinutes].
  static const List<int> lockPauseChoices = [1, 5, 10];

  Duration get trackFade => Duration(seconds: trackFadeSeconds);

  /// The bound is not arbitrary: beyond a second the lines have moved past the
  /// neighbouring ones, so a larger value could only ever be a mistake — and a
  /// slider that could produce one would hide the real problem.
  static const int maxOffsetMs = 1000;

  Duration get lyricsOffset => Duration(milliseconds: lyricsOffsetMs);

  PlaybackSettings copyWith({
    int? lyricsOffsetMs,
    int? trackFadeSeconds,
    bool? lyricsInNotification,
    int? lockBrightness,
    bool? lockShowNext,
    int? lockCloseAfterPauseMinutes,
  }) =>
      PlaybackSettings(
        lyricsOffsetMs: lyricsOffsetMs ?? this.lyricsOffsetMs,
        trackFadeSeconds: trackFadeSeconds ?? this.trackFadeSeconds,
        lyricsInNotification:
            lyricsInNotification ?? this.lyricsInNotification,
        lockBrightness: lockBrightness ?? this.lockBrightness,
        lockShowNext: lockShowNext ?? this.lockShowNext,
        lockCloseAfterPauseMinutes:
            lockCloseAfterPauseMinutes ?? this.lockCloseAfterPauseMinutes,
      );

  Map<String, Object?> toJson() => {
        'lyricsOffsetMs': lyricsOffsetMs,
        'trackFadeSeconds': trackFadeSeconds,
        'lyricsInNotification': lyricsInNotification,
        'lockBrightness': lockBrightness,
        'lockShowNext': lockShowNext,
        'lockCloseAfterPauseMinutes': lockCloseAfterPauseMinutes,
      };

  /// Clamped on the way in, not only in the UI: a hand-edited or truncated file
  /// must not be able to push the display a minute out.
  static PlaybackSettings fromJson(Object? raw) {
    if (raw is! Map) return const PlaybackSettings();
    final offset = raw['lyricsOffsetMs'];
    final fade = raw['trackFadeSeconds'];
    final brightness = raw['lockBrightness'];
    final pause = raw['lockCloseAfterPauseMinutes'];
    // A JSON number: jsonDecode yields a double for `250.0`, and rejecting
    // it as "not an int" silently dropped the user's offset. Any num reads.
    // Each key on its own: a missing one keeps its default, not the other's.
    // Les anciennes clés (alarmFadeIn, autoResumeAfterCall…) sont
    // ignorées : le fondu de réveil et la reprise auto sont intégrés,
    // sans réglage, depuis le 2026-10-21.
    return PlaybackSettings(
      lyricsOffsetMs: offset is num
          ? offset.toInt().clamp(-maxOffsetMs, maxOffsetMs)
          : 0,
      trackFadeSeconds: fade is num
          ? fade.toInt().clamp(0, maxTrackFadeSeconds)
          : 0,
      lyricsInNotification: raw['lyricsInNotification'] == true,
      lockBrightness: brightness is num ? brightness.toInt().clamp(0, 2) : 1,
      lockShowNext: raw['lockShowNext'] != false,
      lockCloseAfterPauseMinutes:
          pause is num && lockPauseChoices.contains(pause.toInt())
          ? pause.toInt()
          : 5,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackSettings &&
          other.lyricsOffsetMs == lyricsOffsetMs &&
          other.trackFadeSeconds == trackFadeSeconds &&
          other.lyricsInNotification == lyricsInNotification &&
          other.lockBrightness == lockBrightness &&
          other.lockShowNext == lockShowNext &&
          other.lockCloseAfterPauseMinutes == lockCloseAfterPauseMinutes;

  @override
  int get hashCode => Object.hash(
    lyricsOffsetMs,
    trackFadeSeconds,
    lyricsInNotification,
    lockBrightness,
    lockShowNext,
    lockCloseAfterPauseMinutes,
  );
}

class PlaybackSettingsStore {
  /// Overridable so tests need no `path_provider`.
  final Directory? root;

  const PlaybackSettingsStore({this.root});

  static const String _fileName = 'playback_settings.json';

  Future<File> _file() async {
    final dir = root ?? await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  /// Defaults on any failure. A setting that cannot be read must not stop
  /// playback, and the default is the neutral value anyway.
  Future<PlaybackSettings> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const PlaybackSettings();
      return PlaybackSettings.fromJson(jsonDecode(await file.readAsString()));
    } catch (error, stack) {
      DebugLog.instance.error(
        'Réglages',
        'Réglages de lecture illisibles : valeurs par défaut appliquées',
        error: error,
        stackTrace: stack,
      );
      return const PlaybackSettings();
    }
  }

  Future<void> save(PlaybackSettings settings) async =>
      AtomicFile.writeString(await _file(), jsonEncode(settings.toJson()));
}
