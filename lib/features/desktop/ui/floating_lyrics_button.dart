/// PC : le bouton des paroles flottantes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/desktop/ui/two_state_button.dart';

/// Shows or closes the floating lyrics. Absent where they cannot exist.
class FloatingLyricsButton extends ConsumerWidget {
  const FloatingLyricsButton({super.key, this.iconSize = 20});

  final double iconSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(floatingLyricsProvider);
    final notifier = ref.read(floatingLyricsProvider.notifier);
    if (!notifier.isAvailable) return const SizedBox.shrink();
    return TwoStateButton(
      isOn: shown,
      iconSize: iconSize,
      icon: Icons.picture_in_picture_alt_outlined,
      iconOn: Icons.picture_in_picture_alt,
      tooltip: shown
          ? 'Fermer les paroles flottantes (F)'
          : 'Paroles flottantes (F)',
      onPressed: () => unawaited(notifier.toggle()),
    );
  }
}
