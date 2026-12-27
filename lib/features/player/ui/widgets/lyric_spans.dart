/// Ce qui compose une ligne de paroles : ses mots, chantés ou non, la voix du
/// duo et la romanisation.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/player/ui/widgets/karaoke_separators.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';

/// The spans for a word-timed line: words already sung (including the
/// current one) in [sungStyle], words still to come in [unsungStyle] —
/// the classic karaoke sweep. A [wordIndex] of -1 means "none sung yet",
/// so a line that is not current renders all its words unsung.
///
/// Un mot est une UNITÉ (`karaokeWordUnits`) : les fragments collés
/// (« Per » « co » « cet ») sont rendus en un seul span « Percocet » qui
/// s'allume d'un bloc dès que son premier fragment est atteint, et un tap
/// dessus cherche le début de l'unité. Une ligne à un fragment par mot
/// se rend exactement comme avant.
///
/// Spaces between words take the style of the word before them; they carry
/// no glyph, so the choice is invisible either way. The styles are explicit
/// on every span, so a word change switches instantly — the 120 ms
/// cross-fade of the line around it does not apply here, on purpose: a
/// fade per word would blur the timing on fast lyrics.
///
/// When [onWordTap] is given, every word seeks to its own start when
/// tapped, and a tap between two words seeks to the start of the word
/// before it — the word just read, as in myspoti's `startAtChar`. The
/// span recognizer wins the hit test over the line's InkWell, so a word
/// tap never also seeks to the line.
List<TextSpan> karaokeWordSpans({
  required LyricLine line,
  required int wordIndex,
  required TextStyle sungStyle,
  required TextStyle unsungStyle,
  void Function(Duration position)? onWordTap,
}) {
  final spans = <TextSpan>[];
  final units = karaokeWordUnits(line);
  for (var k = 0; k < units.length; k++) {
    final unit = units[k];
    if (k > 0 && unit.separatorBefore.isNotEmpty) {
      final previous = units[k - 1];
      spans.add(
        TextSpan(
          text: unit.separatorBefore,
          style: previous.firstIndex <= wordIndex ? sungStyle : unsungStyle,
          recognizer: onWordTap == null
              ? null
              : (TapGestureRecognizer()
                  ..onTap = () => onWordTap(previous.start)),
        ),
      );
    }
    var style = unit.firstIndex <= wordIndex ? sungStyle : unsungStyle;
    // A backing vocal word, sung under the lead line: dimmed and
    // slanted, so the eye reads it as a choir, not as the lead.
    if (unit.isBackground) {
      style = style.copyWith(
        color: backingColor(style.color),
        fontStyle: FontStyle.italic,
      );
    }
    spans.add(
      TextSpan(
        text: unit.text,
        style: style,
        recognizer: onWordTap == null
            ? null
            : (TapGestureRecognizer()..onTap = () => onWordTap(unit.start)),
      ),
    );
  }
  return spans;
}

/// Of a backing vocal: fainter than the lead, whatever the lead's own colour.
Color? backingColor(Color? lead) => lead?.withValues(alpha: lead.a * 0.6);

/// The voice label for a line in a duet, or null when the song is not a
/// duet or the line's singer is unknown. Only the second singer is
/// marked — the first is the default voice, and a line sung together
/// needs no label either.
String? voicePrefix(LyricLine line, bool hasDuet) =>
    hasDuet && line.voice == 2 ? 'V2' : null;

/// The romanization under a line, or null when the line has none to
/// show: the setting is off, the source gave none, or it is identical
/// to the line itself. Same words, another alphabet — never a
/// replacement for the line.
TextSpan? romanizationSpan(
  LyricLine line,
  LyricsAppearance appearance,
  Color dimColor, {
  double fontSize = 12,
}) {
  final romanization = line.romanization;
  if (!appearance.showRomanization) return null;
  if (romanization == null || romanization.trim().isEmpty) return null;
  if (romanization == line.text) return null;
  return TextSpan(
    text: '\n$romanization',
    style: TextStyle(
      fontSize: fontSize * appearance.fontScale,
      color: dimColor,
      fontStyle: FontStyle.italic,
      fontWeight: FontWeight.w400,
    ),
  );
}
