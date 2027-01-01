/// PC : une petite pochette, avec le fin liseré neutre qui la détache du
/// fond quand elle en a la couleur.
library;

import 'package:flutter/material.dart';
import 'package:musync/features/library/ui/widgets/song_artwork.dart';

/// The neutral hairline drawn inside the edge of a cover.
BoxDecoration coverOutline(BuildContext context, double radius) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: (dark ? Colors.white : Colors.black).withValues(alpha: 0.1),
    ),
  );
}

class FramedThumbnail extends StatelessWidget {
  const FramedThumbnail({
    super.key,
    required this.songId,
    required this.size,
    required this.radius,
  });

  final int songId;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      foregroundDecoration: coverOutline(context, radius),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SongArtwork(
          songId: songId,
          size: size,
          placeholder: ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: Center(
              child: Icon(
                Icons.music_note,
                size: size * 0.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
