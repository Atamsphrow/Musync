/// PC : le haut de la zone centrale — le nom de la liste, la recherche, le
/// tri ; ou, pendant une sélection, ses actions.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/library_selection_provider.dart';
import 'package:musync/features/library/ui/library_sections.dart';
import 'package:musync/features/library/ui/library_selection_actions.dart';

class DesktopLibraryHeader extends ConsumerWidget {
  const DesktopLibraryHeader({
    super.key,
    required this.visibleSongs,
    required this.searchField,
    required this.sortButton,
  });

  final List<Song> visibleSongs;
  final Widget searchField;
  final Widget sortButton;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final section = ref.watch(librarySectionProvider);
    final selected = ref.watch(
      librarySelectionProvider.select((s) => s.length),
    );
    final selecting = selected > 0;
    return ColoredBox(
      color: selecting ? scheme.secondaryContainer : scheme.surface,
      child: SizedBox(
        height: 72,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 16, 0),
          child: selecting
              ? _selection(context, ref, selected)
              : switch (section) {
                  LibrarySection.songs => _songs(context, ref),
                  _ => Row(
                    children: [
                      Expanded(child: _Title(section.label)),
                      if (section == LibrarySection.history)
                        IconButton(
                          icon: const Icon(Icons.delete_sweep_outlined),
                          tooltip: 'Effacer l’historique',
                          onPressed: () => confirmClearHistory(context, ref),
                        ),
                    ],
                  ),
                },
        ),
      ),
    );
  }

  Widget _songs(BuildContext context, WidgetRef ref) => Row(
    children: [
      _Title(lyricsStatusLabel(ref.watch(libraryTabProvider))),
      const SizedBox(width: 24),
      Expanded(
        child: Align(
          alignment: Alignment.centerRight,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: searchField,
          ),
        ),
      ),
      const SizedBox(width: 8),
      sortButton,
      IconButton(
        icon: const Icon(Icons.refresh),
        tooltip: 'Actualiser la bibliothèque',
        onPressed: () => ref.read(songListProvider.notifier).refresh(),
      ),
    ],
  );

  Widget _selection(BuildContext context, WidgetRef ref, int count) => Row(
    children: [
      IconButton(
        icon: const Icon(Icons.close),
        tooltip: 'Fermer la sélection (Échap)',
        onPressed: ref.read(librarySelectionProvider.notifier).clear,
      ),
      const SizedBox(width: 8),
      Expanded(child: _Title('$count sélectionné${count > 1 ? 's' : ''}')),
      LibrarySelectionActions(visibleSongs: visibleSongs),
    ],
  );
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: Theme.of(context).textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
    ),
  );
}
