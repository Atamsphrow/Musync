/// PC : la fenêtre de Musync. Le menu à gauche, la bibliothèque au centre,
/// les paroles à droite, la lecture en bas.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/desktop/providers/media_controls_provider.dart';
import 'package:musync/features/desktop/providers/opened_files_provider.dart';
import 'package:musync/features/desktop/providers/tray_provider.dart';
import 'package:musync/features/desktop/ui/artwork_theme.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/desktop/ui/desktop_shortcuts.dart';
import 'package:musync/features/desktop/ui/desktop_sidebar.dart';
import 'package:musync/features/desktop/ui/karaoke_view.dart';
import 'package:musync/features/desktop/ui/now_playing_view.dart';
import 'package:musync/features/desktop/ui/player_bar.dart';
import 'package:musync/features/desktop/ui/side_panel.dart';
import 'package:musync/features/karaoke/ui/karaoke_messages.dart';
import 'package:musync/features/library/providers/music_folders_provider.dart';

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  /// Window widths from which the menu has room for its labels, and the
  /// library for a panel beside it.
  static const double fullSidebarFrom = 1100;
  static const double panelFrom = 980;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  late final ContentRoutes _routes = ContentRoutes(ref);

  bool get _panelFits =>
      MediaQuery.sizeOf(context).width >= DesktopShell.panelFrom;

  void _togglePanel(SidePanel panel) {
    final shown = ref.read(sidePanelProvider.notifier);
    final large = ref.read(nowPlayingOpenProvider.notifier);
    if (large.state || !_panelFits) {
      // In the large view the buttons choose what it shows; asking for what
      // it shows already closes it.
      large.state =
          !(large.state && (shown.state ?? SidePanel.lyrics) == panel);
      shown.state = panel;
      return;
    }
    shown.state = shown.state == panel ? null : panel;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final large = ref.watch(nowPlayingOpenProvider);
    final wanted = ref.watch(sidePanelProvider);
    final panel = _panelFits ? wanted : null;
    // Applied from the start: the saved volume, not full blast.
    ref.watch(desktopVolumeProvider.select((_) => null));
    // The media flyout, and the floating lyrics if they were left open.
    ref.watch(mediaControlsProvider.select((_) => null));
    ref.watch(floatingLyricsProvider.select((_) => null));
    // The icon near the clock, the files opened from Explorer, and the music
    // folders.
    ref
      ..watch(trayProvider)
      ..watch(openedFilesProvider)
      ..watch(libraryWatcherProvider);
    announceKaraoke(context, ref);
    final fullScreen = ref.watch(fullScreenProvider);

    return DesktopShortcuts(
      routes: _routes,
      onTogglePanel: _togglePanel,
      child: Material(
        color: scheme.surface,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _Behind(
              hidden: fullScreen,
              child: Column(
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _Behind(
                          hidden: large,
                          child: Row(
                            children: [
                              DesktopSidebar(
                                collapsed: width < DesktopShell.fullSidebarFrom,
                              ),
                              Expanded(
                                child: ClipRect(
                                  child: Navigator(
                                    key: contentNavigatorKey,
                                    observers: [_routes, appRouteObserver],
                                    onGenerateRoute: AppRouter.generateRoute,
                                  ),
                                ),
                              ),
                              if (panel != null)
                                SizedBox(
                                  width: (width * 0.32).clamp(340.0, 560.0),
                                  child: ArtworkTheme(
                                    child: DesktopSidePanel(panel: panel),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        ArtworkTheme(
                          child: _Rising(
                            child: large ? const NowPlayingView() : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ArtworkTheme(
                    child: DesktopPlayerBar(
                      shownPanel: large ? wanted ?? SidePanel.lyrics : panel,
                      onTogglePanel: _togglePanel,
                    ),
                  ),
                ],
              ),
            ),
            ArtworkTheme(
              child: _Rising(child: fullScreen ? const KaraokeView() : null),
            ),
            const _DropHint(),
          ],
        ),
      ),
    );
  }
}

/// Over everything while files are held above the window.
class _DropHint extends ConsumerWidget {
  const _DropHint();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (!ref.watch(filesHoverProvider)) return const SizedBox.shrink();
    return IgnorePointer(
      child: ColoredBox(
        color: scheme.surface.withValues(alpha: 0.88),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.play_circle_outline, size: 64, color: scheme.primary),
              const SizedBox(height: 16),
              Text(
                'Déposez pour écouter',
                style: textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What a large view covers: still there, but at rest, out of the keyboard's
/// and the screen reader's way.
class _Behind extends StatelessWidget {
  const _Behind({required this.hidden, required this.child});

  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: hidden,
    child: ExcludeSemantics(
      excluding: hidden,
      child: TickerMode(
        enabled: !hidden,
        // At rest, that of the button just clicked could not fade out: it
        // would stay over the large view.
        child: TooltipVisibility(visible: !hidden, child: child),
      ),
    ),
  );
}

/// Rises in, and leaves faster than it came; reversible midway.
class _Rising extends StatelessWidget {
  const _Rising({required this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 260),
    reverseDuration: const Duration(milliseconds: 160),
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.03),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    ),
    child: child ?? const SizedBox.shrink(),
  );
}
