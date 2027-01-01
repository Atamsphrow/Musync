/// Le passage d'une ligne de paroles à la suivante, là où une seule ligne se
/// montre à la fois : paroles flottantes, bulle, veille, mini-lecteur.
library;

import 'package:flutter/widgets.dart';

/// Moves from one line to the next as a list would: the line that is over
/// goes up and fades, the new one comes from below into its place.
///
/// The new one is readable almost at once — a line that takes its time to
/// light up reads as late — and the old one is gone before they mix.
///
/// As wide as it can be, and as high as the new line alone.
class LineChange extends StatelessWidget {
  const LineChange({
    super.key,
    required this.id,
    required this.child,
    this.alignment = Alignment.center,
  });

  static const Duration comesIn = Duration(milliseconds: 320);
  static const Duration goesOut = Duration(milliseconds: 180);

  /// How far a line travels, as a share of its own height.
  static const double _travel = 0.4;

  /// What makes [child] another line. The same one lighting up word by word
  /// goes nowhere.
  final Object? id;
  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final key = ValueKey(id);
    final isStill = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedSwitcher(
      duration: comesIn,
      reverseDuration: goesOut,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: _layOut,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: isStill
            ? child
            : SlideTransition(
                position: animation.drive(
                  Tween(
                    begin: Offset(0, child.key == key ? _travel : -_travel),
                    end: Offset.zero,
                  ),
                ),
                child: child,
              ),
      ),
      child: KeyedSubtree(key: key, child: child),
    );
  }

  /// The old lines are over the new one without counting for the room. All of
  /// them in a [Positioned], which without a side is an ordinary child: a line
  /// keeps its state, and its movement, when it becomes an old one.
  Widget _layOut(Widget? current, List<Widget> previous) => LayoutBuilder(
    builder: (context, room) => SizedBox(
      width: double.infinity,
      child: Stack(
        alignment: alignment,
        clipBehavior: Clip.none,
        children: [
          for (final line in previous)
            Positioned(
              key: line.key,
              left: 0,
              right: 0,
              top: 0,
              bottom: room.hasTightHeight ? 0 : null,
              child: line,
            ),
          if (current != null) Positioned(key: current.key, child: current),
        ],
      ),
    ),
  );
}
