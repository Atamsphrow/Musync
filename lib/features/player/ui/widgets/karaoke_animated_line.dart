import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';

import 'karaoke_math.dart';
import 'karaoke_separators.dart';
import 'lyric_spans.dart';

/// The current line, animated — the word being sung sweeps bright left
/// to right, words lift a couple of pixels as they land and settle back,
/// and a held word swells letter by letter.
///
/// Only this line watches the lyric position, so only it rebuilds sixty
/// times a second; the rest of the view rebuilds only when the line or
/// the word changes. Gated on `karaokeAnimations` by the caller — when
/// the option is off, the static karaoke spans render instead and
/// nothing here is ever built.
class AnimatedKaraokeLine extends ConsumerWidget {
  const AnimatedKaraokeLine({
    super.key,
    required this.line,
    required this.wordIndex,
    required this.sungStyle,
    required this.unsungStyle,
    required this.onWordTap,
    this.prefix,
    this.romanization,
    required this.textAlign,
  });

  final LyricLine line;
  final int wordIndex;
  final TextStyle sungStyle;
  final TextStyle unsungStyle;
  final void Function(Duration position) onWordTap;
  final InlineSpan? prefix;
  final InlineSpan? romanization;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position =
        ref.watch(lyricPositionProvider).valueOrNull ?? Duration.zero;
    return Text.rich(
      TextSpan(
        children: [
          ?prefix,
          ...animatedKaraokeSpans(
            line: line,
            wordIndex: wordIndex,
            position: position,
            sungStyle: sungStyle,
            unsungStyle: unsungStyle,
            onWordTap: onWordTap,
          ),
          ?romanization,
        ],
      ),
      // No line cap: the lyrics view measures each row for the whole line
      // (see SyncedLyricsView). A cap with per-word widget spans did not
      // even ellipsize — the third line was drawn and cut by the next row.
      textAlign: textAlign,
    );
  }
}

/// Part (0..1) de la couleur chantée dans le ton de la partie « pas
/// encore balayée » du mot courant : entre le dim (0) et le chanté (1).
///
/// 0 depuis le 2026-11-16 (décision utilisateur : balayage pur) : la
/// partie pas encore balayée est en dim complet, comme les mots non
/// chantés. Avant, 0,7 pré-éclairait le mot entier dès son début — le
/// mot s'allumait d'un coup en moins clair, puis le balayage le
/// suivait pour bien l'éclairer : on voyait mot à mot + balayage en
/// même temps. À 0, seules les lettres balayées s'allument, en pleine
/// couleur chantée : le contraste est maximal quelle que soit la
/// longueur du mot, court ou long.
const double karaokeSweepBaseMix = 0.0;

/// Le style de la partie non encore balayée du mot courant : à 0, le dim
/// complet (couleur de [unsung]). Garde la graisse de [sung], comme le
/// mot balayé — les deux copies du mot doivent avoir la même largeur,
/// sinon le clip dérive.
@visibleForTesting
TextStyle sweepBaseStyle(TextStyle sung, TextStyle unsung) => sung.copyWith(
  color: Color.lerp(unsung.color, sung.color, karaokeSweepBaseMix),
);

/// The animated spans for a word-timed line at [position]: the word
/// being sung sweeps bright, a word that just ended is still settling
/// back down, and a held word swells letter by letter. Words that are
/// not moving render exactly like the static karaoke spans — plain
/// [TextSpan]s in the sung or unsung style.
///
/// Le mot est une UNITÉ (`karaokeWordUnits`) : les fragments collés d'un
/// mot (« Per » « co » « cet ») forment un seul `WidgetSpan`, un seul
/// balayage (du début du premier fragment à la fin du dernier), un seul
/// soulèvement, et les lettres qui gonflent sont celles du texte joint.
/// Une ligne à un fragment par mot se rend exactement comme avant.
///
/// Three simplifications against myspoti, all deliberate: a growing
/// letter's lean and rise are not drawn — a per-letter sideways shift
/// would need a WidgetSpan per letter and would come apart from the
/// word's layout — the swell (size) carries the effect on its own. Its
/// glow is not drawn either: a held word is swept like any other, so its
/// letters light in full and stay lit (the glow faded back to the unsung
/// tone while the word was still being sung). And the sweep is per word,
/// not across the whole line: the spaces between words fill when the next
/// word starts, as they do in the static spans.
@visibleForTesting
List<InlineSpan> animatedKaraokeSpans({
  required LyricLine line,
  required int wordIndex,
  required Duration position,
  required TextStyle sungStyle,
  required TextStyle unsungStyle,
  required void Function(Duration position) onWordTap,
}) {
  final spans = <InlineSpan>[];
  final units = karaokeWordUnits(line);
  for (var k = 0; k < units.length; k++) {
    final unit = units[k];
    if (k > 0 && unit.separatorBefore.isNotEmpty) {
      // The space between two words takes the style of the word before
      // it; a tap between two words seeks to the start of the word
      // before it — the word just read.
      final previous = units[k - 1];
      spans.add(
        TextSpan(
          text: unit.separatorBefore,
          style: previous.firstIndex <= wordIndex ? sungStyle : unsungStyle,
          recognizer: TapGestureRecognizer()
            ..onTap = () => onWordTap(previous.start),
        ),
      );
    }
    final word = unit.asWord;
    final reached = unit.firstIndex <= wordIndex;
    final isCurrent = unit.contains(wordIndex);
    final isGrowing = isCurrent && isGrowingWord(word, position);
    final lift = wordLiftFraction(word: word, position: position);
    // A backing vocal word, sung under the lead line: dimmed and
    // slanted, so the eye reads it as a choir, not as the lead.
    final wordSung = _wordStyle(word, sungStyle);
    final wordUnsung = _wordStyle(word, unsungStyle);
    // Le ton de la partie pas encore balayée du mot courant.
    final wordBase = sweepBaseStyle(wordSung, wordUnsung);

    Widget? wordWidget;
    if (isCurrent) {
      // The word being sung: two copies in the sung weight, so they are
      // exactly the same width and the clip never drifts — the
      // intermediate one underneath, the bright one clipped to how much
      // of the word has been sung. A held word is swept the same way
      // while its letters swell in turn, alike in both copies; they stay
      // in the text flow, so the word never comes apart.
      Text copy(TextStyle style) => isGrowing
          ? _growingWord(word, position, style)
          : _plainWord(word, style);
      wordWidget = _sweptWord(
        fraction: wordSweepFraction(word: word, position: position),
        sung: copy(wordSung),
        base: copy(wordBase),
      );
    } else if (lift > 0.01) {
      // A word that just ended, still settling back down.
      wordWidget = _plainWord(word, reached ? wordSung : wordUnsung);
    }

    if (wordWidget != null) {
      if (lift > 0.01) {
        wordWidget = Transform.translate(
          offset: Offset(0, -lift * karaokeFullLiftPx),
          child: wordWidget,
        );
      }
      spans.add(
        WidgetSpan(
          // On the baseline of the line, as the plain words are: aligned on
          // its middle, a word made its row taller while it was sung, and
          // the whole line shifted.
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: GestureDetector(
            onTap: () => onWordTap(unit.start),
            child: wordWidget,
          ),
        ),
      );
    } else {
      spans.add(
        TextSpan(
          text: word.text,
          style: reached ? wordSung : wordUnsung,
          recognizer: TapGestureRecognizer()
            ..onTap = () => onWordTap(unit.start),
        ),
      );
    }
  }
  return spans;
}

TextStyle _wordStyle(LyricWord word, TextStyle style) {
  if (!word.isBackground) return style;
  return style.copyWith(
    color: backingColor(style.color),
    fontStyle: FontStyle.italic,
  );
}

/// [word] in [style], on one line: a word never breaks inside itself
/// (« a / ssist / s »).
///
/// Laid out unscaled, like every widget in a `WidgetSpan` here: the
/// paragraph already scales a WidgetSpan by the system text size, so a
/// Text inside that also applied it was scaled twice — wider than the box
/// measured for it, and wrapped inside it.
Text _plainWord(LyricWord word, TextStyle style) => Text(
  word.text,
  style: style,
  textScaler: TextScaler.noScaling,
  softWrap: false,
);

/// A held [word] in [style], laid out like [_plainWord], one span per
/// letter: each letter's size swells as it runs its move.
Text _growingWord(LyricWord word, Duration position, TextStyle style) {
  final baseSize = style.fontSize ?? 16;
  return Text.rich(
    TextSpan(
      children: [
        for (var i = 0; i < word.text.length; i++)
          TextSpan(
            text: word.text[i],
            style: style.copyWith(
              fontSize:
                  baseSize *
                  growingLetter(
                    word: word,
                    charIndex: i,
                    position: position,
                  ).scale,
            ),
          ),
      ],
    ),
    textScaler: TextScaler.noScaling,
    softWrap: false,
  );
}

/// Two copies of a word in the sung weight — [base], the intermediate one,
/// underneath, and [sung], the bright one, clipped to [fraction] of the
/// word's width.
Widget _sweptWord({
  required double fraction,
  required Text sung,
  required Text base,
}) {
  final width = _measureWidth(sung);
  return SizedBox(
    width: width,
    child: Stack(
      children: [
        base,
        ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: fraction.clamp(0.0, 1.0),
            child: SizedBox(width: width, child: sung),
          ),
        ),
      ],
    ),
  );
}

double _measureWidth(Text word) {
  final painter = TextPainter(
    text: word.textSpan ?? TextSpan(text: word.data, style: word.style),
    textDirection: TextDirection.ltr,
  )..layout();
  // Measured every frame of the sweep: the native paragraph is released
  // now, not whenever the garbage collector gets to it.
  final width = painter.width;
  painter.dispose();
  return width;
}
