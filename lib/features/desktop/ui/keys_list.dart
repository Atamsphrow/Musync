/// PC : la liste des touches du clavier, dans Paramètres › Lecture.
library;

import 'package:flutter/material.dart';
import 'package:musync/features/desktop/ui/desktop_shortcuts.dart';

class KeysList extends StatelessWidget {
  const KeysList({super.key});

  /// As many columns as fit, each this wide at least.
  static const double _columnWidth = 300;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Touches du clavier', style: textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(
            'Elles marchent sur toutes les pages, sauf pendant que vous '
            'écrivez dans un champ.',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = (constraints.maxWidth ~/ _columnWidth).clamp(
                1,
                3,
              );
              return Wrap(
                runSpacing: 8,
                children: [
                  for (final (keys, use) in desktopKeys)
                    SizedBox(
                      width: constraints.maxWidth / columns,
                      child: _KeyLine(keys: keys, use: use),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _KeyLine extends StatelessWidget {
  const _KeyLine({required this.keys, required this.use});

  static const double _keysWidth = 92;

  final String keys;
  final String use;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        SizedBox(
          width: _keysWidth,
          child: Align(
            alignment: Alignment.centerLeft,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  keys,
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(use, style: textTheme.bodyMedium)),
      ],
    );
  }
}
