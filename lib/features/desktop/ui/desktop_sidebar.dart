/// PC : le menu de gauche — les listes de la bibliothèque, puis Paramètres.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/ui/library_sections.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';

class DesktopSidebar extends ConsumerWidget {
  const DesktopSidebar({super.key, required this.collapsed});

  static const double width = 224;
  static const double collapsedWidth = 72;

  /// Icons alone, for a small window.
  final bool collapsed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final route = ref.watch(contentRouteProvider);
    final section = ref.watch(librarySectionProvider);
    final tab = ref.watch(libraryTabProvider);
    final counts = ref.watch(lyricsStatusCountsProvider);
    final inLibrary = route != AppRoutes.settings;

    Widget heading(String text) => collapsed
        ? const SizedBox(height: 20)
        : Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Text(
              text,
              style: textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          );

    Widget sectionItem(LibrarySection value) => _SidebarItem(
      icon: value.icon,
      selectedIcon: value.selectedIcon,
      label: value.label,
      collapsed: collapsed,
      selected: inLibrary && section == value,
      onTap: () => unawaited(openLibrarySection(ref, value)),
    );

    return Material(
      color: scheme.surfaceContainerLow,
      child: SizedBox(
        width: collapsed ? collapsedWidth : width,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 20, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  children: [
                    if (!collapsed)
                      Padding(
                        padding: const EdgeInsets.only(left: 16),
                        child: Text(
                          'Musync',
                          style: textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ),
                    heading('Morceaux'),
                    for (final status in LyricsStatus.values.reversed)
                      _SidebarItem(
                        icon: lyricsStatusIcon(status),
                        label: lyricsStatusLabel(status),
                        count: counts[status],
                        collapsed: collapsed,
                        selected:
                            inLibrary &&
                            section == LibrarySection.songs &&
                            tab == status,
                        onTap: () => unawaited(
                          openLibrarySection(
                            ref,
                            LibrarySection.songs,
                            status: status,
                          ),
                        ),
                      ),
                    heading('Pour vous'),
                    sectionItem(LibrarySection.favorites),
                    sectionItem(LibrarySection.history),
                  ],
                ),
              ),
              _SidebarItem(
                icon: Icons.settings_outlined,
                selectedIcon: Icons.settings,
                label: 'Paramètres',
                collapsed: collapsed,
                selected: !inLibrary,
                onTap: () {
                  if (!inLibrary) {
                    ref.read(nowPlayingOpenProvider.notifier).state = false;
                    return;
                  }
                  unawaited(openContentRoute(ref, AppRoutes.settings));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.icon,
    this.selectedIcon,
    required this.label,
    this.count,
    required this.collapsed,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final int? count;
  final bool collapsed;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final color = selected ? scheme.onSecondaryContainer : scheme.onSurface;
    final iconWidget = Icon(
      selected ? selectedIcon ?? icon : icon,
      size: 20,
      color: selected ? color : scheme.onSurfaceVariant,
    );
    final item = Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected ? scheme.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 42),
            child: collapsed
                ? iconWidget
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        iconWidget,
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyMedium?.copyWith(
                              color: color,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (count != null)
                          Text(
                            '$count',
                            style: textTheme.labelMedium?.copyWith(
                              color: selected ? color : scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: collapsed
          ? Tooltip(
              message: count == null ? label : '$label ($count)',
              preferBelow: false,
              child: item,
            )
          : item,
    );
  }
}
