/// PC : le cadre des bandeaux du karaoké, sous les paroles.
library;

import 'package:flutter/material.dart';
import 'package:musync/features/karaoke/ui/karaoke_texts.dart';

class KaraokeStrip extends StatelessWidget {
  const KaraokeStrip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
    child: Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, maxWidth: 640),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: child,
        ),
      ),
    ),
  );
}

/// [text], how much of it is done and a bar; null when nobody knows.
class KaraokeStripProgress extends StatelessWidget {
  const KaraokeStripProgress(this.text, {super.key, required this.share});

  final String text;
  final double? share;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Expanded(child: KaraokeStripText(text)),
          if (share case final share?) ...[
            const SizedBox(width: 8),
            Text(
              percentOf(share),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
      const SizedBox(height: 6),
      LinearProgressIndicator(
        value: share == 0 ? null : share,
        borderRadius: BorderRadius.circular(2),
        semanticsLabel: text,
      ),
    ],
  );
}

class KaraokeStripText extends StatelessWidget {
  const KaraokeStripText(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}
