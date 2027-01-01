/// Lyrics appearance settings: font size, alignment, style, italic and colors.
/// Kept as one immutable object so the player screen and the floating bubble
/// read the same source of truth.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:path_provider/path_provider.dart';

/// The three sizes from the appearance picker (small / medium / large T).
enum LyricsFontSize { small, medium, large }

/// Line alignment: left, center, right.
enum LyricsTextAlign { left, center, right }

/// The two "Abc" styles: plain, or stylized (serif italic).
enum LyricsFontStyle { normal, stylized }

/// Active-line color: plain white, or follow the Material You dynamic color.
enum LyricsColorMode { white, materialYou }

/// How the current line is animated when the karaoke mode is on:
/// [sweep] lights each word progressively (ClipRect sweep, word lift,
/// held-word letters), [instant] lights each word whole the moment it
/// starts. Off means no word animation at all — the line lights up whole.
enum KaraokeAnimationStyle { sweep, instant }

/// The app's light/dark choice. Dark is the default: Musync was dark-only
/// until this setting existed, so nobody's app changes on update.
enum AppThemePreference { system, light, dark }

@immutable
class LyricsAppearance {
  final LyricsFontSize fontSize;
  final LyricsTextAlign textAlign;
  final LyricsFontStyle fontStyle;
  final bool italic;
  final LyricsColorMode colorMode;

  /// The bubble's own color choice, independent from the player screen's.
  final LyricsColorMode bubbleColorMode;

  /// Lyrics written in another alphabet are shown as they are read, in Latin
  /// letters, in place of the original. Off by default: it changes them all.
  final bool romanizeLyrics;

  /// The karaoke mode in « Lecture en cours ». Off by default: the current
  /// line lights up whole, line by line, with no word animation. On, the
  /// words light up one by one — see [karaokeAnimationStyle] for how.
  final bool karaokeAnimations;

  /// Which word animation the karaoke mode uses. Only read when
  /// [karaokeAnimations] is on.
  final KaraokeAnimationStyle karaokeAnimationStyle;

  /// Word by word on every song: lyrics timed per line only get estimated
  /// word timings (see `prepareKaraokeWords`). On by default — without
  /// it, the karaoke mode only moves on the rare word-timed lyrics. Only
  /// read when [karaokeAnimations] is on; never written to the file.
  final bool karaokeEstimatedWords;

  /// Light, dark, or following the system — the whole app, not just the
  /// lyrics. Lives here because « Apparence » is where it is set and where
  /// it is exported/imported from.
  final AppThemePreference themePreference;

  const LyricsAppearance({
    this.fontSize = LyricsFontSize.medium,
    this.textAlign = LyricsTextAlign.center,
    this.fontStyle = LyricsFontStyle.stylized,
    this.italic = true,
    this.colorMode = LyricsColorMode.white,
    this.bubbleColorMode = LyricsColorMode.white,
    this.romanizeLyrics = false,
    this.karaokeAnimations = false,
    this.karaokeAnimationStyle = KaraokeAnimationStyle.sweep,
    this.karaokeEstimatedWords = true,
    this.themePreference = AppThemePreference.dark,
  });

  /// Font scale applied on top of the theme size and the system text scale.
  double get fontScale => switch (fontSize) {
    LyricsFontSize.small => 0.85,
    LyricsFontSize.medium => 1.0,
    LyricsFontSize.large => 1.2,
  };

  LyricsAppearance copyWith({
    LyricsFontSize? fontSize,
    LyricsTextAlign? textAlign,
    LyricsFontStyle? fontStyle,
    bool? italic,
    LyricsColorMode? colorMode,
    LyricsColorMode? bubbleColorMode,
    bool? romanizeLyrics,
    bool? karaokeAnimations,
    KaraokeAnimationStyle? karaokeAnimationStyle,
    bool? karaokeEstimatedWords,
    AppThemePreference? themePreference,
  }) => LyricsAppearance(
    fontSize: fontSize ?? this.fontSize,
    textAlign: textAlign ?? this.textAlign,
    fontStyle: fontStyle ?? this.fontStyle,
    italic: italic ?? this.italic,
    colorMode: colorMode ?? this.colorMode,
    bubbleColorMode: bubbleColorMode ?? this.bubbleColorMode,
    romanizeLyrics: romanizeLyrics ?? this.romanizeLyrics,
    karaokeAnimations: karaokeAnimations ?? this.karaokeAnimations,
    karaokeAnimationStyle:
        karaokeAnimationStyle ?? this.karaokeAnimationStyle,
    karaokeEstimatedWords:
        karaokeEstimatedWords ?? this.karaokeEstimatedWords,
    themePreference: themePreference ?? this.themePreference,
  );

  // Value equality, like LyricsSourceConfig and PlaybackSettings: the
  // class is a Riverpod state object, and without it every copyWith —
  // even one that changes nothing — is a new instance that notifies
  // and rebuilds for nothing.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LyricsAppearance &&
          other.fontSize == fontSize &&
          other.textAlign == textAlign &&
          other.fontStyle == fontStyle &&
          other.italic == italic &&
          other.colorMode == colorMode &&
          other.bubbleColorMode == bubbleColorMode &&
          other.romanizeLyrics == romanizeLyrics &&
          other.karaokeAnimations == karaokeAnimations &&
          other.karaokeAnimationStyle == karaokeAnimationStyle &&
          other.karaokeEstimatedWords == karaokeEstimatedWords &&
          other.themePreference == themePreference;

  @override
  int get hashCode => Object.hash(
    fontSize,
    textAlign,
    fontStyle,
    italic,
    colorMode,
    bubbleColorMode,
    romanizeLyrics,
    karaokeAnimations,
    karaokeAnimationStyle,
    karaokeEstimatedWords,
    themePreference,
  );

  Map<String, Object?> toJson() => {
    'fontSize': fontSize.name,
    'textAlign': textAlign.name,
    'fontStyle': fontStyle.name,
    'italic': italic,
    'colorMode': colorMode.name,
    'bubbleColorMode': bubbleColorMode.name,
    'romanizeLyrics': romanizeLyrics,
    'karaokeAnimations': karaokeAnimations,
    'karaokeAnimationStyle': karaokeAnimationStyle.name,
    'karaokeEstimatedWords': karaokeEstimatedWords,
    'themePreference': themePreference.name,
  };

  static T _enumOf<T>(List<T> values, Object? raw, T fallback) {
    if (raw is String) {
      for (final v in values) {
        if ((v as Enum).name == raw) return v;
      }
    }
    return fallback;
  }

  static LyricsAppearance fromJson(Object? raw) {
    if (raw is! Map) return const LyricsAppearance();
    final m = raw.cast<String, Object?>();
    return LyricsAppearance(
      fontSize: _enumOf(
        LyricsFontSize.values,
        m['fontSize'],
        LyricsFontSize.medium,
      ),
      textAlign: _enumOf(
        LyricsTextAlign.values,
        m['textAlign'],
        LyricsTextAlign.center,
      ),
      fontStyle: _enumOf(
        LyricsFontStyle.values,
        m['fontStyle'],
        LyricsFontStyle.stylized,
      ),
      italic: m['italic'] is bool ? m['italic'] as bool : true,
      colorMode: _enumOf(
        LyricsColorMode.values,
        m['colorMode'],
        LyricsColorMode.white,
      ),
      bubbleColorMode: _enumOf(
        LyricsColorMode.values,
        m['bubbleColorMode'],
        LyricsColorMode.white,
      ),
      // « showRomanization », in older files, only added a line under each.
      romanizeLyrics: m['romanizeLyrics'] is bool
          ? m['romanizeLyrics'] as bool
          : false,
      karaokeAnimations: m['karaokeAnimations'] is bool
          ? m['karaokeAnimations'] as bool
          : false,
      karaokeAnimationStyle: _enumOf(
        KaraokeAnimationStyle.values,
        m['karaokeAnimationStyle'],
        KaraokeAnimationStyle.sweep,
      ),
      karaokeEstimatedWords: m['karaokeEstimatedWords'] is bool
          ? m['karaokeEstimatedWords'] as bool
          : true,
      // Absent from every file written before the setting existed: those
      // stay dark, as they always were.
      themePreference: _enumOf(
        AppThemePreference.values,
        m['themePreference'],
        AppThemePreference.dark,
      ),
    );
  }
}

class LyricsAppearanceStore {
  /// Overridable so tests need no `path_provider`.
  final Directory? root;

  const LyricsAppearanceStore({this.root});

  static const String _fileName = 'lyrics_appearance.json';

  Future<File> _file() async {
    final dir = root ?? await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  /// Defaults on any failure. A setting that cannot be read must not stop
  /// playback, and the default is the neutral value anyway.
  Future<LyricsAppearance> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return const LyricsAppearance();
      return LyricsAppearance.fromJson(jsonDecode(await file.readAsString()));
    } catch (error, stack) {
      DebugLog.instance.error(
        'Réglages',
        'Apparence des paroles illisible : valeurs par défaut appliquées',
        error: error,
        stackTrace: stack,
      );
      return const LyricsAppearance();
    }
  }

  Future<void> save(LyricsAppearance appearance) async =>
      AtomicFile.writeString(await _file(), jsonEncode(appearance.toJson()));
}
