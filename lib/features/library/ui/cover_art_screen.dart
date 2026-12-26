/// Pochettes manquantes : trouver les morceaux sans pochette, chercher la
/// leur en ligne, et ne les intégrer au fichier qu'une fois cochées —
/// annulable ensuite.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/safe_tag_writer.dart';
import 'package:musync/core/id3/tag_edit_journal.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/services/media_store.dart';
import 'package:musync/core/services/shared_http_client.dart';
import 'package:musync/features/library/data/cover_art_search.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/data/tag_cleanup.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/tag_edit_undo.dart';
import 'package:musync/features/library/ui/widgets/song_artwork.dart';
import 'package:musync/features/player/data/artwork_cache.dart';

/// Vrai quand [song] a déjà une pochette.
typedef CoverChecker = Future<bool> Function(Song song);

/// La pochette en ligne de [song], ou null.
typedef CoverFinder = Future<FoundCover?> Function(Song song);

/// Lectures et recherches menées en parallèle.
const int _concurrency = 4;

/// Morceaux cherchés en ligne par appui : chaque pochette pèse 100 à 300 Ko,
/// en mémoire jusqu'à l'intégration, et en données téléchargées.
const int kCoverBatch = 50;

/// Without a cover only when both MediaStore and the file itself say so:
/// MediaStore can miss an embedded picture, and writing over one would
/// replace it — and « Annuler » would then remove the original too.
Future<bool> _defaultChecker(Song song) async {
  if (await ThumbnailCache.instance.entryFor(song.id).future != null) {
    return true;
  }
  return await ArtworkCache.embeddedPictureState(song.filePath) != false;
}

/// Le titre et l'artiste à chercher : ceux que le nettoyage proposerait,
/// sans « (Official Video) » ni artiste inconnu.
({String title, String artist})? coverQueryFor(Song song) {
  final cleaned = proposeTagCleanup(song);
  final title = (cleaned?.newTitle ?? song.title).trim();
  final artist = (cleaned?.newArtist ?? song.artist).trim();
  if (title.isEmpty || artist.isEmpty || MusicScanner.isUnknown(artist)) {
    return null;
  }
  return (title: title, artist: artist);
}

class CoverArtScreen extends ConsumerStatefulWidget {
  final CoverChecker? checker;
  final CoverFinder? finder;
  final CoverWriter? writer;
  final CoverReader? reader;

  /// Whether the phone is on Wi-Fi; remplaçable pour les tests.
  final Future<bool> Function()? onWifi;

  const CoverArtScreen({
    super.key,
    this.checker,
    this.finder,
    this.writer,
    this.reader,
    this.onWifi,
  });

  @override
  ConsumerState<CoverArtScreen> createState() => _CoverArtScreenState();
}

class _CoverArtScreenState extends ConsumerState<CoverArtScreen> {
  final List<({Song song, FoundCover cover})> _found = [];
  final Set<String> _checked = {};
  int _missing = 0;
  int _searched = 0;
  List<Song> _missingSongs = const [];
  bool _onMobileData = false;
  int _notFound = 0;
  String? _phase;
  bool _writing = false;

  late final CoverChecker _checker = widget.checker ?? _defaultChecker;
  late final CoverWriter _writer = widget.writer ?? writeCover;
  late final CoverReader _reader = widget.reader ?? readCover;
  late final CoverFinder _finder = widget.finder ?? _searchOnline;
  late final Future<bool> Function() _onWifi =
      widget.onWifi ?? MediaStore.isWifiConnected;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<FoundCover?> _searchOnline(Song song) {
    final query = coverQueryFor(song);
    if (query == null) return Future.value();
    return CoverArtSearch(ref.read(sharedHttpClientProvider)).find(
      title: query.title,
      artist: query.artist,
      durationMs: song.duration > 0 ? song.duration : null,
    );
  }

  /// Runs [task] over [items], [_concurrency] at a time, while mounted.
  Future<void> _pool<T>(List<T> items, Future<void> Function(T) task) async {
    var next = 0;
    Future<void> worker() async {
      while (mounted && next < items.length) {
        await task(items[next++]);
      }
    }

    await Future.wait([for (var i = 0; i < _concurrency; i++) worker()]);
  }

  Future<void> _run() async {
    final songs = await ref.read(songListProvider.future);
    if (!mounted) return;
    final missing = <Song>[];
    var checked = 0;
    setState(() => _phase = 'Morceaux sans pochette : 0 / ${songs.length}');
    await _pool(songs, (song) async {
      bool has;
      try {
        has = await _checker(song);
      } on Exception {
        has = true; // unknown: leave it alone
      }
      if (!has) missing.add(song);
      checked++;
      if (mounted && checked % 25 == 0) {
        setState(() {
          _phase = 'Morceaux sans pochette : $checked / ${songs.length}';
        });
      }
    });
    if (!mounted) return;
    _missingSongs = missing;
    final wifi = await _onWifi();
    if (!mounted) return;
    setState(() {
      _missing = missing.length;
      _phase = null;
      _onMobileData = !wifi;
    });
    // On Wi-Fi the first batch starts by itself; on mobile data it waits
    // for a tap that says what it will cost.
    if (wifi && missing.isNotEmpty) await _searchNextBatch();
  }

  /// Searches the next [kCoverBatch] songs without a cover.
  Future<void> _searchNextBatch() async {
    final end = (_searched + kCoverBatch).clamp(0, _missingSongs.length);
    final batch = _missingSongs.sublist(_searched, end);
    if (batch.isEmpty) return;
    setState(() => _phase = 'Recherche en ligne : $_searched / $end');
    await _pool(batch, (song) async {
      FoundCover? cover;
      try {
        cover = await _finder(song);
      } on Exception catch (e) {
        DebugLog.instance.info('Pochette', '${song.filePath} : $e');
      }
      if (!mounted) return;
      setState(() {
        _searched++;
        if (cover == null) {
          _notFound++;
        } else {
          _found.add((song: song, cover: cover));
          _checked.add(song.filePath);
        }
        _phase = _searched < end
            ? 'Recherche en ligne : $_searched / $end'
            : null;
      });
    });
  }

  Future<void> _apply() async {
    final messenger = ScaffoldMessenger.of(context);
    final chosen = [
      for (final f in _found)
        if (_checked.contains(f.song.filePath)) f,
    ];
    if (chosen.isEmpty) return;
    if (widget.writer == null && !await ensureBatchWriteAccess()) {
      messenger.showSnackBar(const SnackBar(content: Text(kBatchWriteDenied)));
      return;
    }
    if (!mounted) return;
    final journal = ref.read(tagEditJournalProvider);
    final undo = ref.read(tagEditUndoProvider);
    final batchId = journal.newBatchId(TagEditKind.covers);
    setState(() => _writing = true);
    final done = <Song>[];
    var failed = 0;
    for (var i = 0; i < chosen.length; i++) {
      if (!mounted) break;
      setState(() => _phase = 'Intégration : ${i + 1} / ${chosen.length}');
      final item = chosen[i];
      // Never written without what it takes to undo it, even days later.
      try {
        await journal.add(
          batchId,
          TagEdit(
            songId: item.song.id,
            filePath: item.song.filePath,
            cover: coverFingerprint(item.cover.bytes),
          ),
        );
      } on Exception catch (e) {
        failed++;
        DebugLog.instance.warning(
          'Pochette',
          'Sauvegarde impossible pour ${item.song.filePath}, '
              'rien écrit : $e',
        );
        continue;
      }
      final error = await _writer(item.song, item.cover.bytes);
      if (error != null) {
        failed++;
        DebugLog.instance.warning(
          'Pochette',
          'Intégration impossible pour ${item.song.filePath} : $error',
        );
        await journal.remove(batchId, {item.song.filePath});
        continue;
      }
      done.add(item.song);
      await undo.forgetCover(item.song);
    }
    undo.batchChanged();
    if (!mounted) return;
    final paths = {for (final s in done) s.filePath};
    setState(() {
      _writing = false;
      _phase = null;
      _found.removeWhere((f) => paths.contains(f.song.filePath));
      _checked.removeAll(paths);
    });
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${done.length} pochette${done.length > 1 ? 's' : ''} '
          'intégrée${done.length > 1 ? 's' : ''}'
          '${failed > 0 ? ' — $failed échec${failed > 1 ? 's' : ''}' : ''}',
        ),
        action: done.isEmpty
            ? null
            : SnackBarAction(
                label: 'Annuler',
                onPressed: () =>
                    unawaited(_undo(messenger, undo, journal, batchId)),
              ),
      ),
    );
  }

  Future<void> _undo(
    ScaffoldMessengerState messenger,
    TagEditUndo undo,
    TagEditJournal journal,
    String batchId,
  ) async {
    final batch = await journal.batch(batchId);
    if (batch == null) return;
    final summary = await undo.run(
      batch,
      coverReader: _reader,
      coverWriter: _writer,
    );
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(summary.message)));
    }
  }

  int _remainingInBatch() =>
      (_missingSongs.length - _searched).clamp(0, kCoverBatch);

  @override
  Widget build(BuildContext context) {
    final busy = _phase != null || _writing;
    final allChecked = _found.isNotEmpty && _checked.length == _found.length;
    final summary = _phase ??
        (_missing == 0
            ? 'Tous les morceaux ont une pochette.'
            : '$_missing sans pochette · $_searched cherchée'
                  '${_searched > 1 ? 's' : ''} · ${_found.length} trouvée'
                  '${_found.length > 1 ? 's' : ''} · $_notFound introuvable'
                  '${_notFound > 1 ? 's' : ''}. Rien n’est écrit avant '
                  '« Intégrer », et tout reste annulable dans '
                  'Paramètres › Historique.');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pochettes manquantes'),
        actions: [
          if (_found.isNotEmpty)
            IconButton(
              icon: Icon(allChecked ? Icons.deselect : Icons.select_all),
              tooltip: allChecked ? 'Tout décocher' : 'Tout cocher',
              onPressed: _writing
                  ? null
                  : () => setState(() {
                      if (allChecked) {
                        _checked.clear();
                      } else {
                        _checked.addAll(_found.map((f) => f.song.filePath));
                      }
                    }),
            ),
        ],
        bottom: busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(summary, style: Theme.of(context).textTheme.bodySmall),
          ),
          if (!busy && _searched < _missingSongs.length)
            ListTile(
              leading: const Icon(Icons.travel_explore),
              title: Text(
                _searched == 0
                    ? 'Chercher en ligne '
                          '(${_remainingInBatch()} morceaux)'
                    : 'Chercher les ${_remainingInBatch()} suivants',
              ),
              subtitle: Text(
                '${_missingSongs.length - _searched} restant'
                '${_missingSongs.length - _searched > 1 ? 's' : ''} · '
                '${_onMobileData ? 'données mobiles, ' : ''}'
                'environ ${(_remainingInBatch() * 0.2).ceil()} Mo',
              ),
              onTap: _searchNextBatch,
            ),
          for (final item in _found)
            CheckboxListTile(
              value: _checked.contains(item.song.filePath),
              onChanged: _writing
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _checked.add(item.song.filePath);
                      } else {
                        _checked.remove(item.song.filePath);
                      }
                    }),
              controlAffinity: ListTileControlAffinity.leading,
              secondary: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  item.cover.bytes,
                  width: 56,
                  height: 56,
                  fit: BoxFit.cover,
                  cacheWidth: 168,
                  errorBuilder: (_, _, _) =>
                      const SizedBox(width: 56, height: 56),
                ),
              ),
              title: Text(
                '${item.song.title} — ${item.song.artist}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  item.cover.candidate.source,
                  if ((item.cover.candidate.album ?? '').isNotEmpty)
                    item.cover.candidate.album!,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
      floatingActionButton: _checked.isEmpty || _writing
          ? null
          : FloatingActionButton.extended(
              onPressed: _apply,
              icon: const Icon(Icons.image_outlined),
              label: Text('Intégrer (${_checked.length})'),
            ),
    );
  }
}
