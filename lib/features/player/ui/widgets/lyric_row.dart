/// Une ligne de la vue des paroles : elle s'allume, se chante, puis s'éteint.
library;

import 'package:flutter/material.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/player/ui/widgets/karaoke_animated_line.dart';
import 'package:musync/features/player/ui/widgets/karaoke_separators.dart';
import 'package:musync/features/player/ui/widgets/lyric_spans.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';

TextAlign lyricsTextAlign(LyricsTextAlign align) => switch (align) {
  LyricsTextAlign.left => TextAlign.left,
  LyricsTextAlign.center => TextAlign.center,
  LyricsTextAlign.right => TextAlign.right,
};

Alignment lyricsAlignment(LyricsTextAlign align) => switch (align) {
  LyricsTextAlign.left => Alignment.centerLeft,
  LyricsTextAlign.center => Alignment.center,
  LyricsTextAlign.right => Alignment.centerRight,
};

/// A line of the lyrics, current or not.
///
/// Every line has the same weight and the same place at all times: the one
/// being sung only comes a little closer and lights up. A line that turned
/// bold as its turn came grew wider, sometimes onto one more row, and the
/// whole list jumped at each change.
class LyricRow extends StatefulWidget {
  const LyricRow({
    super.key,
    required this.line,
    required this.isCurrent,
    required this.wordIndex,
    required this.appearance,
    required this.baseStyle,
    required this.smallSize,
    required this.hasDuet,
    required this.onSeek,
  });

  static const FontWeight weight = FontWeight.w700;

  /// Quick: a line slow to light up reads as late.
  static const Duration lightsUp = Duration(milliseconds: 160);

  /// Slower, so that the eye passes from one line to the next.
  static const Duration goesDark = Duration(milliseconds: 450);

  static const double _restingScale = 0.94;

  /// How much of their colour the other lines keep, and the words still to
  /// come of the current one.
  static const double _restingAlpha = 0.45;
  static const double _waitingAlpha = 0.6;

  /// Its words split into real ones, estimated when the option asks for it.
  final LyricLine line;
  final bool isCurrent;

  /// The word being sung, -1 before the first one.
  final int wordIndex;

  final LyricsAppearance appearance;
  final TextStyle baseStyle;

  /// Size of what stands beside the line: romanization, voice.
  final double smallSize;
  final bool hasDuet;
  final void Function(Duration position) onSeek;

  @override
  State<LyricRow> createState() => _LyricRowState();
}

class _LyricRowState extends State<LyricRow> {
  /// How far it was sung: a line goes dark as it was left.
  late int _reached = widget.wordIndex;

  @override
  void didUpdateWidget(LyricRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isCurrent || widget.line != oldWidget.line) {
      _reached = widget.wordIndex;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isStill = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder(
      tween: Tween<double>(end: widget.isCurrent ? 1 : 0),
      duration: isStill
          ? Duration.zero
          : widget.isCurrent
          ? LyricRow.lightsUp
          : LyricRow.goesDark,
      curve: Curves.easeOut,
      builder: (context, light, _) => Transform.scale(
        scale: isStill
            ? 1
            : LyricRow._restingScale + (1 - LyricRow._restingScale) * light,
        alignment: lyricsAlignment(widget.appearance.textAlign),
        child: _text(context, light),
      ),
    );
  }

  /// The line, [light] from 0 (dark) to 1 (lit).
  Widget _text(BuildContext context, double light) {
    final LyricRow(:line, :appearance, :smallSize) = widget;
    final quiet = Theme.of(context).colorScheme.onSurfaceVariant;
    final resting = quiet.withValues(alpha: LyricRow._restingAlpha);
    TextStyle lit(Color color) => widget.baseStyle.copyWith(
      color: Color.lerp(resting, color, light),
      fontWeight: LyricRow.weight,
    );
    final sung = lit(lyricsActiveColor(context, appearance));
    final unsung = lit(quiet.withValues(alpha: LyricRow._waitingAlpha));
    final textAlign = lyricsTextAlign(appearance.textAlign);

    // In a duet, the second singer's lines carry a small marker.
    final voice = voicePrefix(line, widget.hasDuet);
    final prefix = voice == null
        ? null
        : TextSpan(
            text: '$voice · ',
            style: TextStyle(
              fontSize: smallSize,
              color: unsung.color,
              fontWeight: FontWeight.w600,
            ),
          );
    final romanization = romanizationSpan(
      line,
      appearance,
      unsung.color!,
      fontSize: smallSize,
    );

    // Words that do not cover the line's text exactly are not shown as such:
    // no karaoke is better than karaoke with other words.
    final hasWords =
        appearance.karaokeAnimations &&
        line.hasWordTimings &&
        karaokeWordSeparators(line) != null;
    if (hasWords &&
        light > 0 &&
        appearance.karaokeAnimationStyle == KaraokeAnimationStyle.sweep) {
      return AnimatedKaraokeLine(
        line: line,
        wordIndex: _reached,
        sungStyle: sung,
        unsungStyle: unsung,
        onWordTap: widget.onSeek,
        prefix: prefix,
        romanization: romanization,
        textAlign: textAlign,
      );
    }
    return Text.rich(
      TextSpan(
        children: [
          ?prefix,
          if (hasWords)
            // A tap on any word seeks to it, current line or not.
            ...karaokeWordSpans(
              line: line,
              wordIndex: _reached,
              onWordTap: widget.onSeek,
              sungStyle: sung,
              unsungStyle: unsung,
            )
          else
            TextSpan(text: line.text, style: sung),
          ?romanization,
        ],
      ),
      style: sung,
      textAlign: textAlign,
    );
  }
}
