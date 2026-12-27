/// "Try another source": pick one lyrics source and ask it alone.
///
/// The automatic search asks every source and ranks the hits, which is
/// right most of the time — but when it picks wrong, or when a source was
/// set aside and the user knows it is back, this sheet forces one source.
/// A tap asks that source even when it is set aside (the bypass), and the
/// outcome feeds the health like any other search.
///
/// Each row shows what the sheet knows about the source: how many of the
/// current results came from it (and whether any are word-timed), that it
/// already said "no lyrics" for this query, or that it is set aside and
/// for how long. A set-aside row stays tappable — greyed, not disabled.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/features/lyrics/data/filename_guess.dart';
import 'package:musync/features/lyrics/data/lyrics_source_health.dart';
import 'package:musync/features/lyrics/providers/search_provider.dart';

/// Opens the sheet. [title]/[artist] are the query the sheet asks with;
/// [filenameGuess] ranks the answers like the main search does.
Future<void> showSourcePickerSheet({
  required BuildContext context,
  required String title,
  required String artist,
  String? album,
  int? durationMs,
  FilenameGuess? filenameGuess,
}) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => _SourcePickerSheet(
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      filenameGuess: filenameGuess,
    ),
  );
}

class _SourcePickerSheet extends ConsumerStatefulWidget {
  const _SourcePickerSheet({
    required this.title,
    required this.artist,
    this.album,
    this.durationMs,
    this.filenameGuess,
  });

  final String title;
  final String artist;
  final String? album;
  final int? durationMs;
  final FilenameGuess? filenameGuess;

  @override
  ConsumerState<_SourcePickerSheet> createState() =>
      _SourcePickerSheetState();
}

class _SourcePickerSheetState extends ConsumerState<_SourcePickerSheet> {
  /// The answer of the last source asked, shown in the sheet itself: a
  /// snackbar would land behind the sheet, on the page below, unseen.
  String? _message;

  String get title => widget.title;
  String get artist => widget.artist;
  String? get album => widget.album;
  int? get durationMs => widget.durationMs;
  FilenameGuess? get filenameGuess => widget.filenameGuess;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final repository = ref.watch(lyricsRepositoryProvider);
    final health = ref.watch(lyricsSourceHealthProvider);
    final results = ref.watch(lyricsSearchResultsProvider);
    final isLoading = ref.watch(lyricsSearchLoadingProvider);
    final trackKey = lyricsHealthTrackKey(title, artist);
    final names = repository.sourceNames;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Essayer une autre source',
                    style: textTheme.titleLarge,
                  ),
                ),
                if (isLoading)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Force une source précise quand la recherche automatique '
              'choisit mal. Une source mise de côté peut être forcée.',
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(
                _message!,
                style: textTheme.bodyMedium?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: names.length,
                itemBuilder: (context, index) {
                  final name = names[index];
                  final fromSource =
                      results.where((r) => r.source == name).toList();
                  final setAside = health.setAsideRemaining(name);
                  final missing = health.isMissing(trackKey, name);

                  final String subtitle;
                  if (setAside != null) {
                    final minutes = (setAside.inSeconds / 60).ceil();
                    subtitle =
                        'Mise de côté · réessai dans $minutes min — '
                        '${isDesktop ? 'cliquer' : 'toucher'} pour forcer';
                  } else if (fromSource.isNotEmpty) {
                    final n = fromSource.length;
                    final wordTimed = fromSource.any((r) => r.hasWordTimings);
                    subtitle =
                        '$n résultat${n > 1 ? 's' : ''}'
                        '${wordTimed ? ' · Mot à mot' : ''}';
                  } else if (missing) {
                    subtitle = 'Rien trouvé pour ce morceau';
                  } else {
                    subtitle = 'Aucun résultat pour cette recherche';
                  }

                  return ListTile(
                    leading: Icon(
                      setAside != null ? Icons.cloud_off_outlined : Icons.cloud_outlined,
                      color: setAside != null
                          ? scheme.onSurfaceVariant
                          : scheme.primary,
                    ),
                    title: Text(
                      name,
                      style: setAside != null
                          ? TextStyle(color: scheme.onSurfaceVariant)
                          : null,
                    ),
                    subtitle: Text(subtitle),
                    trailing: fromSource.any((r) => r.hasWordTimings)
                        ? Chip(
                            label: const Text('Mot à mot'),
                            backgroundColor: scheme.tertiaryContainer,
                            labelStyle: textTheme.labelSmall?.copyWith(
                              color: scheme.onTertiaryContainer,
                            ),
                            side: BorderSide.none,
                          )
                        : null,
                    onTap: isLoading
                        ? null
                        : () => _askOne(name),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _askOne(String sourceName) async {
    setState(() => _message = null);
    // Kept to put back: one source finding nothing must not empty the list
    // the full search had found.
    final before = ref.read(lyricsSearchResultsProvider);
    final found = await performLyricsSearch(
      ref,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      explicit: true,
      sourceName: sourceName,
      filenameGuess: filenameGuess,
    );
    if (!mounted) return;
    final error = ref.read(lyricsSearchErrorProvider);
    if (error != null || found.isEmpty) {
      ref.read(lyricsSearchErrorProvider.notifier).state = null;
      ref.read(lyricsSearchResultsProvider.notifier).state = before;
      setState(() {
        _message = error ?? '$sourceName n’a rien trouvé pour ce morceau.';
      });
      return;
    }
    Navigator.pop(context);
  }
}
