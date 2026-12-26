/// PC : la tonalité du morceau, un demi-ton à la fois, pour le chanter à sa
/// hauteur.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/providers/song_keys.dart';
import 'package:musync/features/player/providers/player_provider.dart';

class KeyControl extends ConsumerWidget {
  const KeyControl({super.key, this.iconSize = 20});

  final double iconSize;

  /// « +2 », « 0 », « −3 ».
  static String textOf(int key) => switch (key) {
    0 => '0',
    > 0 => '+$key',
    _ => '−${-key}',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final song = ref.watch(currentSongProvider);
    if (song == null) return const SizedBox.shrink();
    final key = ref.watch(currentKeyProvider);
    VoidCallback? choose(int key) => key.abs() > SongKeysNotifier.furthest
        ? null
        : () =>
              unawaited(ref.read(songKeysProvider.notifier).choose(song, key));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          iconSize: iconSize,
          icon: const Icon(Icons.remove),
          tooltip: 'Un demi-ton plus bas',
          onPressed: choose(key - 1),
        ),
        _Value(key, onReset: key == 0 ? null : choose(0)),
        IconButton(
          iconSize: iconSize,
          icon: const Icon(Icons.add),
          tooltip: 'Un demi-ton plus haut',
          onPressed: choose(key + 1),
        ),
      ],
    );
  }
}

/// The key in figures; a press on it goes back to the song's own.
class _Value extends StatelessWidget {
  const _Value(this.songKey, {required this.onReset});

  final int songKey;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Tooltip(
      message: onReset == null
          ? 'En demi-tons : 0 est la tonalité du morceau'
          : 'Revenir à la tonalité du morceau',
      child: InkWell(
        onTap: onReset,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Tonalité',
                style: textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              Text(
                KeyControl.textOf(songKey),
                style: textTheme.titleSmall?.copyWith(
                  color: songKey == 0 ? null : scheme.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
