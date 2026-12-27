/// The library's other views, behind the bottom navigation bar: Favoris and
/// Historique. « Morceaux » stays the existing screen.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/library/providers/library_selection_provider.dart';
import 'package:musync/features/library/providers/favorites_provider.dart';
import 'package:musync/features/library/providers/listening_history_provider.dart';
import 'package:musync/features/library/ui/song_collection.dart';

/// The destinations of the library's navigation bar, in order.
enum LibrarySection { songs, favorites, history }

/// The view the library shows.
final librarySectionProvider = StateProvider<LibrarySection>(
  (ref) => LibrarySection.songs,
);

/// Goes to [section]; a selection in progress belongs to the view it leaves.
void selectLibrarySection(WidgetRef ref, LibrarySection section) {
  if (section == ref.read(librarySectionProvider)) return;
  FocusManager.instance.primaryFocus?.unfocus();
  ref.read(librarySelectionProvider.notifier).clear();
  ref.read(librarySectionProvider.notifier).state = section;
}

extension LibrarySectionLabel on LibrarySection {
  String get label => switch (this) {
    LibrarySection.songs => 'Morceaux',
    LibrarySection.favorites => 'Favoris',
    LibrarySection.history => 'Historique',
  };

  IconData get icon => switch (this) {
    LibrarySection.songs => Icons.library_music_outlined,
    LibrarySection.favorites => Icons.favorite_border,
    LibrarySection.history => Icons.history,
  };

  IconData get selectedIcon => switch (this) {
    LibrarySection.songs => Icons.library_music,
    LibrarySection.favorites => Icons.favorite,
    LibrarySection.history => Icons.history,
  };
}

/// Loading, error and data for the section bodies, in one place.
Widget _asyncBody<T>(
  AsyncValue<T> value,
  Widget Function(T data) data,
) => switch (value) {
  AsyncData(:final value) => data(value),
  AsyncError() => const CollectionEmptyState(
    icon: Icons.error_outline,
    title: 'Bibliothèque illisible',
    message: 'Revenez sur « Morceaux » et tirez vers le bas pour relancer '
        'l’analyse.',
  ),
  _ => const Center(child: CircularProgressIndicator()),
};

class FavoritesSection extends ConsumerWidget {
  const FavoritesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _asyncBody(
      ref.watch(favoriteSongsProvider),
      (songs) => SongCollectionList(
        songs: songs,
        queueName: 'Favoris',
        empty: CollectionEmptyState(
          icon: Icons.favorite_border,
          title: 'Aucun favori',
          message: isDesktop
              ? 'Cliquez sur le cœur, en bas, pour retrouver ici le morceau '
                    'en cours.'
              : 'Touchez « Favori » dans Lecture en cours pour retrouver '
                    'un morceau ici.',
        ),
      ),
    );
  }
}

/// Which list the history shows.
enum _HistoryOrder { recent, mostPlayed }

class HistorySection extends ConsumerStatefulWidget {
  const HistorySection({super.key});

  @override
  ConsumerState<HistorySection> createState() => _HistorySectionState();
}

class _HistorySectionState extends ConsumerState<HistorySection> {
  _HistoryOrder _order = _HistoryOrder.recent;

  /// A swipe left or right goes from one list to the other, like the
  /// library's tabs; the buttons above follow, and a tap on them slides.
  final PageController _pages = PageController();

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _show(_HistoryOrder order) {
    setState(() => _order = order);
    unawaited(
      _pages.animateToPage(
        order.index,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: SegmentedButton<_HistoryOrder>(
            segments: const [
              ButtonSegment(
                value: _HistoryOrder.recent,
                icon: Icon(Icons.schedule),
                label: Text('Récents'),
              ),
              ButtonSegment(
                value: _HistoryOrder.mostPlayed,
                icon: Icon(Icons.trending_up),
                label: Text('Les plus écoutés'),
              ),
            ],
            selected: {_order},
            onSelectionChanged: (s) => _show(s.first),
            showSelectedIcon: false,
          ),
        ),
        Expanded(
          child: PageView(
            controller: _pages,
            onPageChanged: (index) =>
                setState(() => _order = _HistoryOrder.values[index]),
            children: const [
              _HistoryList(order: _HistoryOrder.recent),
              _HistoryList(order: _HistoryOrder.mostPlayed),
            ],
          ),
        ),
      ],
    );
  }
}

/// One of the two history lists, live: a listen counted updates it.
class _HistoryList extends ConsumerWidget {
  final _HistoryOrder order;

  const _HistoryList({required this.order});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final songs = ref.watch(
      order == _HistoryOrder.recent
          ? recentSongsProvider
          : mostPlayedSongsProvider,
    );
    // « Les plus écoutés » shows how many times: the order alone did not
    // say whether the first track was played 3 times or 300.
    final history = order == _HistoryOrder.mostPlayed
        ? ref.watch(listeningHistoryProvider)
        : null;
    return _asyncBody(
      songs,
      (list) => SongCollectionList(
        songs: list,
        queueName: order == _HistoryOrder.recent
            ? 'Récents'
            : 'Les plus écoutés',
        badgeFor: history == null
            ? null
            : (song) => listenCountBadge(history[song.filePath]?.count),
        empty: const CollectionEmptyState(
          icon: Icons.history,
          title: 'Rien pour l’instant',
          message: 'Un morceau écouté plus de 30 secondes apparaît ici.',
        ),
      ),
    );
  }
}

/// Asks before wiping the history; the app bar's action in Historique.
Future<void> confirmClearHistory(BuildContext context, WidgetRef ref) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.delete_sweep_outlined),
      title: const Text('Effacer l’historique ?'),
      content: const Text(
        'Les écoutes récentes et les compteurs sont supprimés. Vos morceaux '
        'et vos favoris ne changent pas.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Effacer'),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await ref.read(listeningHistoryProvider.notifier).clear();
  }
}

/// The badge for [count] listens: « 12× », read as « 12 écoutes ». Null for
/// no count.
({String badge, String label})? listenCountBadge(int? count) {
  if (count == null || count <= 0) return null;
  return (badge: '$count×', label: '$count écoute${count > 1 ? 's' : ''}');
}
