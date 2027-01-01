/// PC : la ligne chantée dans la petite fenêtre — allumée d'un coup, mot à
/// mot ou en balayage, comme les paroles de Musync.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:musync/features/desktop/floating/floating_lyrics_content.dart';

/// The line being sung — or the track, when there is none — as large as the
/// room lets it be on two rows.
class FloatingLine extends StatelessWidget {
  const FloatingLine({super.key, required this.content, required this.style});

  static const double _smallest = 15;

  /// Share of the room one row takes, so that a second one still fits.
  static const double _rowShare = 0.42;

  static const int _rows = 2;

  /// Of a word still to come.
  static const double _unsungAlpha = 0.45;

  final FloatingLyricsContent content;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final color = Color(content.color);
    // Merged by hand: measured in another font than the one drawn, the size
    // would be wrong.
    final base = DefaultTextStyle.of(
      context,
    ).style.merge(style).copyWith(fontWeight: FontWeight.w700, color: color);
    final line = content.line ?? content.title;
    return LayoutBuilder(
      builder: (context, constraints) {
        final lit = base.copyWith(
          fontSize: _fittingSize(line, base, constraints.biggest),
        );
        return Center(
          child: content.words.isEmpty
              ? _text(line, lit)
              : _WordByWord(
                  content: content,
                  measure: () => _painter(line, lit, constraints.maxWidth),
                  sung: _text(line, lit),
                  unsung: _text(
                    line,
                    lit.copyWith(color: color.withValues(alpha: _unsungAlpha)),
                  ),
                ),
        );
      },
    );
  }

  static Widget _text(String text, TextStyle style) => Text(
    text,
    textAlign: TextAlign.center,
    maxLines: _rows,
    overflow: TextOverflow.ellipsis,
    // The size is measured here, the user's own scale included.
    textScaler: TextScaler.noScaling,
    style: style,
  );

  /// Lays [text] out exactly as [_text] does.
  static TextPainter _painter(String text, TextStyle style, double width) =>
      TextPainter(
        text: TextSpan(text: text, style: style),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
        maxLines: _rows,
        ellipsis: '…',
      )..layout(maxWidth: width);

  double _fittingSize(String text, TextStyle style, Size room) {
    var size = max(
      _smallest,
      room.height * _rowShare / 1.2 * content.fontScale,
    );
    while (size > _smallest) {
      final painter = _painter(
        text,
        style.copyWith(fontSize: size),
        room.width,
      );
      final fits = !painter.didExceedMaxLines && painter.height <= room.height;
      painter.dispose();
      if (fits) break;
      size -= 1;
    }
    return max(size, _smallest);
  }
}

/// [sung] over [unsung], uncovered up to where the song is.
class _WordByWord extends StatefulWidget {
  const _WordByWord({
    required this.content,
    required this.measure,
    required this.sung,
    required this.unsung,
  });

  final FloatingLyricsContent content;
  final TextPainter Function() measure;
  final Widget sung;
  final Widget unsung;

  @override
  State<_WordByWord> createState() => _WordByWordState();
}

class _WordByWordState extends State<_WordByWord>
    with SingleTickerProviderStateMixin {
  late final Ticker _clock = createTicker(_advance);

  /// Where the song is, from what Musync last said.
  late final ValueNotifier<int> _position = ValueNotifier(
    widget.content.position,
  );
  late TextPainter _painter = widget.measure();

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_WordByWord oldWidget) {
    super.didUpdateWidget(oldWidget);
    _painter.dispose();
    _painter = widget.measure();
    if (widget.content != oldWidget.content) _follow();
  }

  @override
  void dispose() {
    _clock.dispose();
    _position.dispose();
    _painter.dispose();
    super.dispose();
  }

  void _follow() {
    _clock.stop();
    _position.value = widget.content.position;
    if (widget.content.playing && _wordEnd != null) _clock.start();
  }

  /// When the word filling up is over; null when none is.
  int? get _wordEnd {
    final FloatingLyricsContent(:words, :reached, :isSwept) = widget.content;
    if (!isSwept || reached == 0 || reached > words.length) return null;
    return words[reached - 1].end;
  }

  void _advance(Duration elapsed) {
    _position.value = widget.content.position + elapsed.inMilliseconds;
    // Musync says when the next one starts.
    if (_position.value >= (_wordEnd ?? 0)) _clock.stop();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      widget.unsung,
      ExcludeSemantics(
        child: ClipPath(
          clipper: _SungPart(widget.content, _painter, _position),
          child: widget.sung,
        ),
      ),
    ],
  );
}

class _SungPart extends CustomClipper<Path> {
  _SungPart(this.content, this.painter, this.position)
    : super(reclip: position);

  final FloatingLyricsContent content;
  final TextPainter painter;
  final ValueNotifier<int> position;

  @override
  Path getClip(Size size) {
    final path = Path();
    final words = content.words.take(content.reached);
    for (final (i, word) in words.indexed) {
      final isLast = i == content.reached - 1;
      final share = isLast && content.isSwept
          ? _shareOf(word, position.value)
          : 1.0;
      _uncover(path, word, share);
    }
    return path;
  }

  static double _shareOf(FloatingWord word, int position) =>
      ((position - word.start) / max(word.end - word.start, 1)).clamp(0.0, 1.0);

  /// Adds the first [share] of [word]: it may be cut over two rows.
  void _uncover(Path path, FloatingWord word, double share) {
    final boxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: word.from, extentOffset: word.to),
    );
    var left = share * boxes.fold(0.0, (sum, it) => sum + it.right - it.left);
    for (final box in boxes) {
      if (left <= 0) return;
      final width = min(left, box.right - box.left);
      left -= width;
      final fromRight = box.direction == TextDirection.rtl;
      path.addRect(
        Rect.fromLTRB(
          fromRight ? box.right - width : box.left,
          box.top,
          fromRight ? box.right : box.left + width,
          box.bottom,
        ),
      );
    }
  }

  @override
  bool shouldReclip(_SungPart oldClipper) =>
      oldClipper.content != content || oldClipper.painter != painter;
}
