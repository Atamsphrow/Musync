/// PC : tout ce qui montre le morceau en cours — barre du bas, paroles,
/// grande vue — prend les couleurs de sa pochette, d'un seul tenant.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/theme/app_theme.dart';
import 'package:musync/core/theme/artwork_scheme_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';

class ArtworkTheme extends ConsumerStatefulWidget {
  const ArtworkTheme({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ArtworkTheme> createState() => _ArtworkThemeState();
}

class _ArtworkThemeState extends ConsumerState<ArtworkTheme> {
  /// Kept while the next cover is being read: going through the app's own
  /// colours between two tracks would flash.
  ColorScheme? _scheme;
  ThemeData? _theme;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final songId = ref.watch(currentSongProvider.select((s) => s?.id));
    if (songId == null) {
      _scheme = null;
    } else {
      final artwork = ref.watch(
        artworkSchemeProvider(
          ArtworkSchemeRequest(songId: songId, brightness: base.brightness),
        ),
      );
      if (artwork is AsyncData<ColorScheme?>) _scheme = artwork.value;
    }
    final scheme = _scheme?.brightness == base.brightness
        ? _scheme!
        : base.colorScheme;
    // Rebuilt even for the app's own colours: a ThemeData read back from the
    // context has merged text styles, which cannot be animated to raw ones.
    if (_theme?.colorScheme != scheme) _theme = AppTheme.fromScheme(scheme);
    return AnimatedTheme(
      data: _theme!,
      duration: const Duration(milliseconds: 400),
      child: widget.child,
    );
  }
}
