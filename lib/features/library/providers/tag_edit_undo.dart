/// Écrire et annuler les modifications en lot (titres, artistes, pochettes),
/// depuis les écrans d'entretien comme depuis Paramètres › Historique.
///
/// Tenu par un `Ref` d'application : le bouton « Annuler » d'un message
/// survit à l'écran qui l'a montré.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/safe_tag_writer.dart';
import 'package:musync/core/id3/tag_edit_journal.dart';
import 'package:musync/core/id3/tag_metadata.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/ui/widgets/song_artwork.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:path/path.dart' as p;

/// Écrit un titre et/ou un artiste, rien d'autre. Null en cas de succès,
/// sinon le message d'échec. Remplaçable pour les tests.
typedef TagCleanupWriter = Future<String?> Function(
  Song song, {
  String? title,
  String? artist,
});

/// Les tags actuels d'un fichier (titre, artiste), pour pouvoir annuler.
typedef TagCleanupReader = Future<({String? title, String? artist})> Function(
  Song song,
);

/// Écrit [artwork] dans [song] (vide : retire la pochette). Null en cas de
/// succès, sinon le message d'échec.
typedef CoverWriter = Future<String?> Function(Song song, Uint8List artwork);

/// La pochette que porte le fichier de [song], ou null.
typedef CoverReader = Future<Uint8List?> Function(Song song);

TrackMetadata _only({String? title, String? artist, Uint8List? artwork}) => (
  title: title,
  artist: artist,
  album: null,
  albumArtist: null,
  genre: null,
  year: null,
  trackNumber: null,
  trackTotal: null,
  discNumber: null,
  discTotal: null,
  composer: null,
  comment: null,
  artwork: artwork,
);

Future<String?> writeTitleArtist(Song song, {String? title, String? artist}) =>
    writeTagsSafely(
      mediaStoreId: song.id,
      filePath: song.filePath,
      metadata: _only(title: title, artist: artist),
      askEachFile: false,
    );

Future<({String? title, String? artist})> readTitleArtist(Song song) async {
  // The ID3 reader knows MP3 only: for another container, the values the
  // library shows are the file's own (MediaStore reads every format), a
  // placeholder meaning « no tag ».
  if (!song.filePath.toLowerCase().endsWith('.mp3')) {
    return (
      title: song.title,
      artist: MusicScanner.isUnknown(song.artist) ? null : song.artist,
    );
  }
  final tags = await Id3Reader.readMetadata(song.filePath);
  return (title: tags.title, artist: tags.artist);
}

Future<String?> writeCover(Song song, Uint8List artwork) => writeTagsSafely(
  mediaStoreId: song.id,
  filePath: song.filePath,
  metadata: _only(artwork: artwork),
  askEachFile: false,
);

Future<Uint8List?> readCover(Song song) async =>
    (await Id3Reader.readFullMetadata(song.filePath)).artwork;

final tagEditJournalProvider = Provider<TagEditJournal>(
  (ref) => TagEditJournal(),
);

/// Les lots annulables, du plus récent au plus ancien.
final tagEditBatchesProvider = FutureProvider<List<TagEditBatch>>(
  (ref) => ref.read(tagEditJournalProvider).list(),
);

final tagEditUndoProvider = Provider<TagEditUndo>(TagEditUndo.new);

/// Le résultat d'une annulation.
class TagUndoSummary {
  final int restored;

  /// Modifiés depuis : laissés tels quels.
  final int changed;

  /// Fichiers disparus de la bibliothèque.
  final int missing;
  final int failed;

  const TagUndoSummary({
    this.restored = 0,
    this.changed = 0,
    this.missing = 0,
    this.failed = 0,
  });

  String get message {
    String plural(int n, String one, String many) => '$n ${n > 1 ? many : one}';
    return [
      plural(restored, 'morceau rétabli', 'morceaux rétablis'),
      if (changed > 0)
        '${plural(changed, 'modifié', 'modifiés')} depuis, '
            'laissé${changed > 1 ? 's' : ''} tel${changed > 1 ? 's' : ''} '
            'quel${changed > 1 ? 's' : ''}',
      if (missing > 0) plural(missing, 'introuvable', 'introuvables'),
      if (failed > 0) plural(failed, 'échec', 'échecs'),
    ].join(' — ');
  }
}

enum _Outcome { restored, unchanged, changed, failed }

class TagEditUndo {
  final Ref _ref;

  const TagEditUndo(this._ref);

  /// Remet les valeurs d'avant pour chaque morceau de [batch] qui porte
  /// encore celles de Musync. Ce qui n'a pas pu être rétabli reste dans
  /// l'historique.
  Future<TagUndoSummary> run(
    TagEditBatch batch, {
    TagCleanupReader titleReader = readTitleArtist,
    TagCleanupWriter titleWriter = writeTitleArtist,
    CoverReader coverReader = readCover,
    CoverWriter coverWriter = writeCover,
    void Function(int done, int total)? onProgress,
  }) async {
    final songs = await _ref.read(songListProvider.future);
    final byPath = {for (final s in songs) s.filePath: s};
    // A renamed file keeps its MediaStore id.
    final byId = {for (final s in songs) s.id: s};
    final settled = <String>{};
    var restored = 0, changed = 0, missing = 0, failed = 0;
    for (final (index, edit) in batch.edits.indexed) {
      onProgress?.call(index + 1, batch.edits.length);
      final song = byPath[edit.filePath] ?? byId[edit.songId];
      if (song == null) {
        missing++;
        continue;
      }
      final outcome = await _guarded(song, () => switch (batch.kind) {
        TagEditKind.titles => _undoTitle(song, edit, titleReader, titleWriter),
        TagEditKind.covers => _undoCover(song, edit, coverReader, coverWriter),
      });
      switch (outcome) {
        case _Outcome.restored:
          restored++;
          settled.add(edit.filePath);
        case _Outcome.unchanged:
          settled.add(edit.filePath);
        case _Outcome.changed:
          changed++;
        case _Outcome.failed:
          failed++;
      }
    }
    await _ref.read(tagEditJournalProvider).remove(batch.id, settled);
    batchChanged();
    return TagUndoSummary(
      restored: restored,
      changed: changed,
      missing: missing,
      failed: failed,
    );
  }

  /// La bibliothèque et l'historique se relisent, même si l'écran qui a
  /// écrit le lot est déjà fermé.
  void batchChanged() {
    _ref.invalidate(songListProvider);
    _ref.invalidate(tagEditBatchesProvider);
  }

  static Future<_Outcome> _guarded(
    Song song,
    Future<_Outcome> Function() undo,
  ) async {
    try {
      return await undo();
    } on Exception catch (error) {
      DebugLog.instance.warning(
        'Annulation',
        'Impossible pour ${p.basename(song.filePath)}',
        error: error,
      );
      return _Outcome.failed;
    }
  }

  Future<_Outcome> _undoTitle(
    Song song,
    TagEdit edit,
    TagCleanupReader reader,
    TagCleanupWriter writer,
  ) async {
    final now = await reader(song);
    bool same(String? a, String? b) => (a ?? '').trim() == (b ?? '').trim();
    final title = edit.oldTitle != null && same(now.title, edit.newTitle)
        ? edit.oldTitle
        : null;
    final artist = edit.oldArtist != null && same(now.artist, edit.newArtist)
        ? edit.oldArtist
        : null;
    if (title == null && artist == null) {
      final asBefore =
          (edit.oldTitle == null || same(now.title, edit.oldTitle)) &&
          (edit.oldArtist == null || same(now.artist, edit.oldArtist));
      return asBefore ? _Outcome.unchanged : _Outcome.changed;
    }
    final error = await writer(song, title: title, artist: artist);
    if (error != null) return _Outcome.failed;
    refreshCurrent(
      song,
      title: title == null
          ? song.title
          : title.isEmpty
          ? p.basenameWithoutExtension(song.filePath)
          : title,
      artist: artist == null
          ? song.artist
          : artist.isEmpty
          ? MusicScanner.unknownArtist
          : artist,
    );
    return _Outcome.restored;
  }

  Future<_Outcome> _undoCover(
    Song song,
    TagEdit edit,
    CoverReader reader,
    CoverWriter writer,
  ) async {
    final now = await reader(song);
    if (now == null || now.isEmpty) return _Outcome.unchanged;
    if (coverFingerprint(now) != edit.cover) return _Outcome.changed;
    // The song had no cover: removing this one restores it.
    final error = await writer(song, Uint8List(0));
    if (error != null) return _Outcome.failed;
    await forgetCover(song);
    return _Outcome.restored;
  }

  /// Le lecteur affiche tout de suite les nouveaux tags du morceau en cours.
  void refreshCurrent(
    Song song, {
    required String title,
    required String artist,
  }) {
    // Never start a player just for this.
    if (!_ref.exists(audioPlayerServiceProvider)) return;
    final service = _ref.read(audioPlayerServiceProvider);
    if (service.currentSong?.id != song.id) return;
    service.updateCurrentSongMetadata(
      title: title,
      artist: artist,
      album: song.album,
    );
  }

  Future<void> forgetCover(Song song) async {
    ThumbnailCache.instance.evict(song.id);
    if (!_ref.exists(audioPlayerServiceProvider)) return;
    try {
      await _ref.read(audioPlayerServiceProvider).forgetArtwork(song);
    } on Exception {
      // Only a stale cover in the player until the next track.
    }
  }
}
