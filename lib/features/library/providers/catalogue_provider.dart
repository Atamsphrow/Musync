/// The catalogue: the library narrowed by a live search and a lyrics-status tab.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/utils/text_search.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/lyrics_text_index.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

final lyricsStatusScannerProvider = Provider<LyricsStatusScanner>(
  (ref) => LyricsStatusScanner(),
);

/// Lyrics status for every track, keyed by file path.
///
/// Rebuilt whenever the library is, and cheap on the second pass: the scanner
/// keeps what it read, and only re-opens files whose modification time moved.
final lyricsStatusProvider = FutureProvider<Map<String, LyricsStatus>>((
  ref,
) async {
  final songs = await ref.watch(songListProvider.future);
  final result = await ref
      .read(lyricsStatusScannerProvider)
      .statusOfAll(songs.map((song) => song.filePath));
  return result;
});

/// The live filter. Matched against title and artist, case-insensitively,
/// then against the lyrics (see [lyricsSearchMatchesProvider]).
final librarySearchProvider = StateProvider<String>((ref) => '');

/// Which of the three tabs is showing.
final libraryTabProvider = StateProvider<LyricsStatus>(
  (ref) => LyricsStatus.none,
);

/// The library split into the three tabs, once.
///
/// Deliberately watches neither the tab nor the search box, so switching tabs
/// does not recompute it. That is what made the switch perceptibly slow: the
/// filter below watched the tab, so every tap walked all 1876 tracks again to
/// produce a list that had already been produced. Grouping is the same amount of
/// work as filtering for one tab — done once for all three instead of once per
/// tap.
///
/// Recomputed only when the library or its statuses actually change: a scan, or
/// a write that moves a track from one tab to another.
final songsByStatusProvider =
    Provider<AsyncValue<Map<LyricsStatus, List<Song>>>>((ref) {
      final songsAsync = ref.watch(songListProvider);
      final statusAsync = ref.watch(lyricsStatusProvider);

      if (songsAsync.hasError) {
        return AsyncValue.error(
          songsAsync.error!,
          songsAsync.stackTrace ?? StackTrace.empty,
        );
      }
      if (statusAsync.hasError) {
        return AsyncValue.error(
          statusAsync.error!,
          statusAsync.stackTrace ?? StackTrace.empty,
        );
      }

      final songs = songsAsync.valueOrNull;
      final statuses = statusAsync.valueOrNull;
      if (songs == null || statuses == null) return const AsyncValue.loading();

      final grouped = {for (final s in LyricsStatus.values) s: <Song>[]};
      for (final song in songs) {
        grouped[statuses[song.filePath] ?? LyricsStatus.none]!.add(song);
      }
      return AsyncValue.data(grouped);
    });

/// A folded search key per track, computed once per library rather than per
/// keystroke.
///
/// `foldForSearch` allocates a string. Calling it on the title and the artist of
/// every track, on every character typed, is roughly four thousand throwaway
/// strings per keystroke on this library — which is exactly the kind of cost
/// that shows up as a search box that stutters.
/// Clé de recherche d'un morceau : EXACTEMENT ce que la recherche
/// bibliothèque utilise (pliage insensible aux accents et à la casse).
///
/// Partagée avec les outils de l'assistant IA : « !lance … » doit trouver ce
/// que la recherche trouve, sur toute la bibliothèque.
String songSearchKey(Song song) =>
    '${foldForSearch(song.title)}\n${foldForSearch(song.artist)}';

final _searchKeysProvider = Provider<Map<String, String>>((ref) {
  final songs = ref.watch(songListProvider).valueOrNull;
  if (songs == null) return const {};

  // Joined on a newline, not a space, so a query cannot straddle the boundary
  // and match the tail of a title against the head of an artist. A single-line
  // text field cannot produce one, which keeps this exactly equivalent to the
  // two separate `contains` calls it replaces.
  return {
    for (final song in songs) song.filePath: songSearchKey(song),
  };
});

/// The lyrics text of every track that has some, for searching by a verse.
final lyricsTextIndexProvider = Provider<LyricsTextIndex>(
  (ref) => LyricsTextIndex(),
);

/// Shorter than this, a query would match a verse of almost every song:
/// the lyrics are only searched from this many folded characters on.
const int kLyricsSearchMinLength = 4;

/// The index, refreshed whenever the statuses are (a lyric written, a file
/// edited elsewhere): only files whose modification time moved are re-read.
///
/// Only ever built once someone searches: [lyricsSearchMatchesProvider]
/// watches it past [kLyricsSearchMinLength] characters, never before.
final lyricsSearchIndexProvider =
    FutureProvider<Map<String, LyricsTextEntry>>((ref) async {
      final statuses = await ref.watch(lyricsStatusProvider.future);
      return ref.read(lyricsTextIndexProvider).refresh([
        for (final MapEntry(:key, :value) in statuses.entries)
          if (value != LyricsStatus.none) key,
      ]);
    });

/// The songs whose lyrics contain the search, with the verse to show.
class LyricsSearchMatches {
  /// File path → the line (or the two lines) where the search was found.
  final Map<String, String> snippets;

  /// True while the index is being built: the first search after a launch
  /// reads every file with lyrics, which takes a few seconds.
  final bool indexing;

  const LyricsSearchMatches(this.snippets, {this.indexing = false});

  static const none = LyricsSearchMatches({});
}

/// The lyrics side of the library search, computed once for all three tabs
/// rather than once per tab on every keystroke.
final lyricsSearchMatchesProvider = Provider<LyricsSearchMatches>((ref) {
  final query = foldLyricsForSearch(ref.watch(librarySearchProvider));
  if (query.length < kLyricsSearchMinLength) return LyricsSearchMatches.none;

  final index = ref.watch(lyricsSearchIndexProvider);
  final entries = index.valueOrNull;
  if (entries == null) {
    return LyricsSearchMatches(const {}, indexing: index.isLoading);
  }
  final snippets = <String, String>{};
  for (final MapEntry(:key, :value) in entries.entries) {
    if (!value.folded.contains(query)) continue;
    snippets[key] = lyricsSnippet(value.lines, query) ?? '';
  }
  return LyricsSearchMatches(snippets, indexing: index.isLoading);
});

/// How many tracks sit in each tab, for the counts on the tab labels.
/// Null value = statuses still scanning; the UI shows "…" instead of a
/// misleading zero.
final lyricsStatusCountsProvider = Provider<Map<LyricsStatus, int?>>((ref) {
  final grouped = ref.watch(songsByStatusProvider).valueOrNull;
  if (grouped == null) return {for (final s in LyricsStatus.values) s: null};

  return {for (final entry in grouped.entries) entry.key: entry.value.length};
});

/// One tab of the library after the search filter.
///
/// Parameterised by tab rather than reading [libraryTabProvider]: the three
/// tabs now live side by side in a `TabBarView`, so each page watches its own
/// slice while the user swipes between them.
///
/// Shows the song list immediately while the lyrics statuses load in the
/// background: blocking the whole catalogue on a 1500-file scan made the
/// app feel slow to open. While statuses are pending, the tab filter is
/// bypassed (all songs shown) and the tab counts show "…"; once the scan
/// lands, each tab's filter applies as before.
/// The « Mot à mot » filter of the Synchronisées tab: only the songs whose
/// lyrics are timed word by word.
final syncedWordsOnlyProvider = StateProvider<bool>((ref) => false);

/// The paths of every song with word timings, refreshed whenever the word
/// store changes (a lyric written, a file moved, an import).
final wordTimedPathsProvider = FutureProvider<Set<String>>((ref) {
  final store = ref.watch(lyricsWordTimingsStoreProvider);
  void refresh() => ref.invalidateSelf();
  store.revision.addListener(refresh);
  ref.onDispose(() => store.revision.removeListener(refresh));
  return store.pathsWithWords();
});

final filteredSongsForTabProvider =
    Provider.family<AsyncValue<List<Song>>, LyricsStatus>((ref, tab) {
      final grouped = ref.watch(songsByStatusProvider);
      // Folded once here, not once per song.
      final query = foldForSearch(ref.watch(librarySearchProvider).trim());
      // Watched here rather than inside the branch below, so the dependency
      // does not appear and disappear as the box is typed into and cleared.
      final keys = ref.watch(_searchKeysProvider);
      // Watched unconditionally too; it is itself empty for short queries.
      final lyricHits = ref.watch(lyricsSearchMatchesProvider).snippets;
      // Fallback while statuses load: the raw song list, unfiltered by tab.
      final songsAsync = ref.watch(songListProvider);

      // Only on the Synchronisées tab, and only while the filter is on.
      final wordsOnly =
          tab == LyricsStatus.synced && ref.watch(syncedWordsOnlyProvider);
      final wordTimed = wordsOnly
          ? ref.watch(wordTimedPathsProvider).valueOrNull
          : null;

      List<Song> applyQuery(List<Song> songs) {
        final timed = wordTimed;
        final byWords = !wordsOnly
            ? songs
            : timed == null
            ? const <Song>[]
            : [
                for (final song in songs)
                  if (timed.contains(song.filePath)) song,
              ];
        if (query.isEmpty) return byWords;
        // Title and artist hits first, then the songs found by a verse.
        final byName = <Song>[];
        final byLyrics = <Song>[];
        for (final song in byWords) {
          if ((keys[song.filePath] ?? '').contains(query)) {
            byName.add(song);
          } else if (lyricHits.containsKey(song.filePath)) {
            byLyrics.add(song);
          }
        }
        return byLyrics.isEmpty ? byName : [...byName, ...byLyrics];
      }

      return grouped.when(
        data: (byStatus) => AsyncValue.data(
          applyQuery(byStatus[tab] ?? const <Song>[]),
        ),
        // Statuses still scanning: show everything now, filter when ready.
        loading: () => songsAsync.whenData(applyQuery),
        error: (e, st) => AsyncValue.error(e, st),
      );
    });

/// The library after both filters, for whichever tab is selected.
///
/// Kept for the readers that only care about the visible tab (the app bar's
/// batch action, the locate routine); the tab pages themselves watch
/// [filteredSongsForTabProvider] directly.
final filteredSongsProvider = Provider<AsyncValue<List<Song>>>((ref) {
  final tab = ref.watch(libraryTabProvider);
  return ref.watch(filteredSongsForTabProvider(tab));
});
