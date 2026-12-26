/// PC : la petite fenêtre de paroles elle-même, dans son propre moteur
/// (lyricsWindowMain, dans main.dart).
///
/// Nothing in here may take the focus: asking for it would bring the window
/// forward and steal the keyboard from the one being used. Hence no
/// MaterialApp — its navigator does ask — and no tooltip, which needs one.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/desktop/floating/floating_lyrics_content.dart';

const MethodChannel floatingLyricsChannel = MethodChannel(
  'musync/lyrics_window',
);

void _tell(String message) =>
    unawaited(floatingLyricsChannel.invokeMethod<void>(message));

class FloatingLyricsApp extends StatefulWidget {
  const FloatingLyricsApp({super.key});

  @override
  State<FloatingLyricsApp> createState() => _FloatingLyricsAppState();
}

class _FloatingLyricsAppState extends State<FloatingLyricsApp> {
  FloatingLyricsContent _content = const FloatingLyricsContent();

  @override
  void initState() {
    super.initState();
    floatingLyricsChannel.setMethodCallHandler((call) async {
      final content = call.arguments;
      if (call.method != 'content' || content is! Map || !mounted) return;
      setState(() => _content = FloatingLyricsContent.fromMap(content));
    });
    _tell('ready');
  }

  @override
  void dispose() {
    floatingLyricsChannel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: Theme(
      data: ThemeData(brightness: Brightness.dark),
      child: ExcludeFocus(child: FloatingLyricsView(content: _content)),
    ),
  );
}

class FloatingLyricsView extends StatefulWidget {
  const FloatingLyricsView({super.key, required this.content});

  final FloatingLyricsContent content;

  @override
  State<FloatingLyricsView> createState() => _FloatingLyricsViewState();
}

class _FloatingLyricsViewState extends State<FloatingLyricsView> {
  static const Duration _fade = Duration(milliseconds: 150);

  /// Height of the strip under the line: the next one, or the buttons.
  static const double _strip = 40;

  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final content = widget.content;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: Color(content.background),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => _tell('dragStart'),
          onPanUpdate: (_) => _tell('move'),
          onPanEnd: (_) => _tell('dragEnd'),
          child: Stack(
            children: [
              // Clear of the closing button on the right, and centred.
              Positioned.fill(
                left: 44,
                right: 44,
                top: 10,
                bottom: _strip + 6,
                child: _Line(content: content),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 6,
                height: _strip,
                child: _CrossFade(
                  showSecond: _hovered,
                  duration: _fade,
                  first: _NextLine(content: content),
                  second: _Controls(content: content),
                ),
              ),
              Positioned(
                right: 6,
                top: 6,
                child: _Revealed(
                  shown: _hovered,
                  duration: _fade,
                  child: _Button(
                    icon: Icons.close,
                    label: 'Fermer les paroles flottantes',
                    message: 'close',
                    size: 18,
                    // Hidden under the mouse, it may never see it leave.
                    onTap: () => setState(() => _hovered = false),
                  ),
                ),
              ),
              Positioned(
                right: 0,
                bottom: 0,
                child: _Revealed(
                  shown: _hovered,
                  duration: _fade,
                  child: const _ResizeHandle(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

TextStyle _lyricsStyle(FloatingLyricsContent content) => TextStyle(
  fontFamily: content.serif ? serifFontFamily : null,
  fontStyle: content.italic ? FontStyle.italic : FontStyle.normal,
  height: 1.2,
  letterSpacing: -0.2,
);

/// The line being sung — or the track, when there is none — as large as the
/// window lets it be on two rows.
class _Line extends StatelessWidget {
  const _Line({required this.content});

  static const double _smallest = 15;

  /// Share of the room one row takes, so that a second one still fits.
  static const double _rowShare = 0.42;

  final FloatingLyricsContent content;

  @override
  Widget build(BuildContext context) {
    final color = Color(content.color);
    // Merged by hand: measured in another font than the one drawn, the size
    // would be wrong.
    final style = DefaultTextStyle.of(context).style
        .merge(_lyricsStyle(content))
        .copyWith(fontWeight: FontWeight.w700, color: color);
    final line = content.line;
    final sung = content.sung;
    final shown = line ?? content.title;
    final text = line != null && sung != null
        ? TextSpan(
            children: [
              TextSpan(text: line.substring(0, min(sung, line.length))),
              TextSpan(
                text: line.substring(min(sung, line.length)),
                style: TextStyle(color: color.withValues(alpha: 0.45)),
              ),
            ],
          )
        : TextSpan(text: shown);
    return LayoutBuilder(
      builder: (context, constraints) => Center(
        child: Text.rich(
          text,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          // The size is measured here, the user's own scale included.
          textScaler: TextScaler.noScaling,
          style: style.copyWith(
            fontSize: _fittingSize(shown, style, constraints.biggest),
          ),
        ),
      ),
    );
  }

  double _fittingSize(String text, TextStyle style, Size room) {
    var size = max(
      _smallest,
      room.height * _rowShare / 1.2 * content.fontScale,
    );
    while (size > _smallest) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: style.copyWith(fontSize: size),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
      )..layout(maxWidth: room.width);
      final fits = !painter.didExceedMaxLines && painter.height <= room.height;
      painter.dispose();
      if (fits) break;
      size -= 1;
    }
    return max(size, _smallest);
  }
}

class _NextLine extends StatelessWidget {
  const _NextLine({required this.content});

  final FloatingLyricsContent content;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Center(
      child: Text(
        // Before the first line, whose title is above, the artist.
        content.line == null ? content.artist : content.next,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _lyricsStyle(
          content,
        ).copyWith(fontSize: 15, color: Colors.white.withValues(alpha: 0.66)),
      ),
    ),
  );
}

class _Controls extends StatelessWidget {
  const _Controls({required this.content});

  final FloatingLyricsContent content;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      const _Button(
        icon: Icons.skip_previous,
        label: 'Morceau précédent',
        message: 'previous',
      ),
      const SizedBox(width: 8),
      _Button(
        icon: content.playing ? Icons.pause : Icons.play_arrow,
        label: content.playing ? 'Pause' : 'Lecture',
        message: 'playPause',
        size: 28,
      ),
      const SizedBox(width: 8),
      const _Button(
        icon: Icons.skip_next,
        label: 'Morceau suivant',
        message: 'next',
      ),
    ],
  );
}

class _Button extends StatelessWidget {
  const _Button({
    required this.icon,
    required this.label,
    required this.message,
    this.size = 24,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String message;
  final double size;

  /// Done before [message] is sent.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    button: true,
    child: InkResponse(
      radius: 20,
      onTap: () {
        onTap?.call();
        _tell(message);
      },
      child: SizedBox.square(
        dimension: 40,
        child: Icon(icon, size: size, color: Colors.white),
      ),
    ),
  );
}

class _ResizeHandle extends StatelessWidget {
  const _ResizeHandle();

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeUpLeftDownRight,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => _tell('dragStart'),
      onPanUpdate: (_) => _tell('resize'),
      onPanEnd: (_) => _tell('dragEnd'),
      child: SizedBox.square(
        dimension: 28,
        child: Icon(
          Icons.south_east,
          size: 14,
          color: Colors.white.withValues(alpha: 0.6),
        ),
      ),
    ),
  );
}

/// Faded out, a control is not there for the mouse either.
class _Revealed extends StatelessWidget {
  const _Revealed({
    required this.shown,
    required this.duration,
    required this.child,
  });

  final bool shown;
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !shown,
    child: AnimatedOpacity(
      opacity: shown ? 1 : 0,
      duration: duration,
      child: child,
    ),
  );
}

class _CrossFade extends StatelessWidget {
  const _CrossFade({
    required this.showSecond,
    required this.duration,
    required this.first,
    required this.second,
  });

  final bool showSecond;
  final Duration duration;
  final Widget first;
  final Widget second;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      _Revealed(shown: !showSecond, duration: duration, child: first),
      _Revealed(shown: showSecond, duration: duration, child: second),
    ],
  );
}
