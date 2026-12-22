import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:musync/core/utils/swap_file.dart';
import 'package:musync/core/id3/audio_container.dart';
import 'package:musync/core/id3/id3_tag.dart';
import 'package:musync/core/id3/m4a_writer.dart';
import 'package:musync/core/id3/lrc_parser.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/id3/tag_metadata.dart';
import 'package:synchronized/synchronized.dart';

/// Raised when lyrics can't be written. Carries a message meant to be shown to
/// the user, since every cause here is something only they can act on: a file
/// the app isn't allowed to touch, or a tag format it won't risk rewriting.
class Id3WriteException implements Exception {
  final String message;
  final Object? cause;

  const Id3WriteException(this.message, [this.cause]);

  @override
  String toString() =>
      'Id3WriteException: $message${cause == null ? '' : ' (cause : $cause)'}';
}

/// The write failed after it had started changing the file in place: the
/// head of the tag may be torn. Unlike every other [Id3WriteException],
/// the file is not known to be untouched — a caller holding a backup must
/// keep it (and offer it), not discard it as a copy of an unchanged state.
class Id3PartialWriteException extends Id3WriteException {
  const Id3PartialWriteException(super.message, [super.cause]);
}

/// Whether [error], thrown by a tag write, may have left the file changed —
/// the one case where the undo backup taken before the write must be kept.
bool writeMayHaveChangedFile(Object error) => error is Id3PartialWriteException;

/// Writes USLT (plain) and SYLT (synchronised) lyrics into an MP3's ID3 tag.
///
/// Every other frame is carried across untouched, and the tag keeps its
/// original major version — see `id3_tag.dart` for why that matters.
class Id3Writer {
  const Id3Writer._();

  /// ISO-639-2 code stored in the lyrics frames. The API takes a language but
  /// nothing in Musync surfaces it, and 'eng' is what every tagger defaults to.
  static const List<int> _language = [0x65, 0x6E, 0x67]; // 'eng'

  /// Slack left after the frames on a full rewrite, so the next few edits can
  /// grow into the existing tag instead of moving the audio again.
  static const int _padding = 4096;

  /// One lock per target path. Writes to different files never wait on each
  /// other; writes to the same file queue. Two concurrent writes on one track
  /// used to interleave on the fast path and read torn bytes on the slow one
  /// — Dart is single-threaded, but every await in the read-compute-write
  /// cycle is a point where the other write can slip in. Same per-path
  /// pattern as the status cache's AtomicFile.
  static final Map<String, Lock> _locks = <String, Lock>{};

  static Lock _lockFor(String path) => _locks.putIfAbsent(path, Lock.new);

  /// Replaces the lyrics frames of [filePath].
  ///
  /// Passing null (or empty) for both removes any lyrics already there.
  /// Throws [Id3WriteException] if the file can't be written.
  static Future<void> writeLyrics(
    String filePath, {
    SyncedLyrics? synced,
    UnsyncedLyrics? unsynced,
  }) =>
      // Serialised per path: without this, two concurrent writes on the
      // same track interleave — the fast path overwrites the head twice
      // and the slow path renames over a half-read original.
      _lockFor(filePath).synchronized(
        () => _writeLyrics(filePath, synced: synced, unsynced: unsynced),
      );

  static Future<void> _writeLyrics(
    String filePath, {
    SyncedLyrics? synced,
    UnsyncedLyrics? unsynced,
  }) async {
    final file = File(filePath);
    bool exists;
    try {
      exists = await file.exists();
    } on FileSystemException catch (e) {
      throw Id3WriteException('Fichier introuvable : $filePath', e);
    }
    if (!exists) {
      throw Id3WriteException('Fichier introuvable : $filePath');
    }

    final ({Uint8List bytes, int length}) head;
    try {
      head = await _readTagHead(file);
    } on FileSystemException catch (e) {
      throw Id3WriteException(
        'Lecture impossible : ${e.osError?.message ?? e.message}',
        e,
      );
    }
    final bytes = head.bytes;

    // The format is named before a single byte is written.
    //
    // Without this, an M4A took the "no tag yet" path below and had an ID3v2
    // tag prepended to it — which moves every byte of an MP4 container down and
    // invalidates the absolute atom offsets inside `moov`. The track stopped
    // playing, and Musync said the lyrics had been saved.
    final container = AudioContainerReader.detect(bytes);
    if (container == AudioContainer.mp4) {
      // M4A has its own writer: lyrics go in the `©lyr` atom as LRC text,
      // via atomic temp-file + verify + rename, with stco/co64 fixup. The
      // LRC text follows the same rule as the MP3 USLT frame so Musicolet
      // sees the timings.
      final plain = _plainFrameFor(synced, unsynced);
      try {
        await M4aWriter.writeLrc(filePath, plain?.text);
      } on M4aWriteException catch (e) {
        throw Id3WriteException(e.message, e.cause);
      } on FileSystemException catch (e) {
        // `M4aWriter.writeLrc` ne convertit pas ses propres accès fichier
        // (`exists()` préliminaire) : sans ça, un `FileSystemException` brut
        // échapperait au contrat « Throws Id3WriteException ».
        throw Id3WriteException(
          'Lecture impossible : ${e.osError?.message ?? e.message}',
          e,
        );
      }
      return;
    }
    if (!container.isWritable) {
      throw Id3WriteException(
        'Musync écrit les paroles dans les fichiers MP3. '
        'Celui-ci est un fichier ${container.label}, et y écrire l\'abîmerait.',
      );
    }

    final tag = Id3Tag.parse(bytes) ?? Id3Tag.empty();
    // A truncated file can declare a tag bigger than itself: trusting
    // declaredSize would then allocate hundreds of MB for the fast path
    // and bloat the file to match. Refusing is honest — the audio is
    // damaged too.
    if (tag.audioOffset > head.length) {
      throw Id3WriteException(
        'Tag ID3 corrompu (fichier tronqué) : '
        'impossible d\'y écrire des paroles.',
      );
    }
    if (!tag.isSupported) {
      throw Id3WriteException(
        'Tag ID3v2.${tag.majorVersion} non pris en charge. Réencoder le fichier '
        'en ID3v2.3 ou v2.4 avant d\'ajouter des paroles.',
      );
    }

    // The plain frame carries the timings too, as LRC text.
    //
    // SYLT is the frame the spec intends for this, and it is written below —
    // but support for it is patchy, and Musicolet is one of the players that
    // ignores it and reads `[mm:ss.xx]` prefixes out of the plain frame
    // instead. A track written with SYLT alone showed up there as ordinary
    // unsynchronised lyrics. Writing both costs a few hundred bytes and is what
    // makes the timings visible outside Musync.
    //
    // The caller's own text is kept only when it already carries the timings.
    //
    // The sync editor's does: it emits LRC as soon as anything is timed, and
    // its version is worth preferring because it also holds the lines the user
    // deliberately left untimed — `[Refrain]` and friends — which SyncedLyrics
    // does not carry and which deriving from it would silently drop.
    //
    // The search screen's does not. LRCLIB hands back the timed lyric and a
    // plain transcription side by side, and passing the plain one straight
    // through wrote a USLT with no timings in it at all — so a track fetched
    // online still showed up unsynchronised in Musicolet, which is the whole
    // failure this is meant to fix. Trusting the caller unconditionally was the
    // wrong contract; the guarantee belongs here, at the one place that writes.
    final plain = _plainFrameFor(synced, unsynced);

    final frames = <Id3Frame>[
      // Keep everything that isn't lyrics, in its original order.
      for (final frame in tag.frames)
        if (frame.id != 'SYLT' && frame.id != 'USLT') frame,
      if (synced != null && synced.isNotEmpty)
        _buildSyltFrame(synced, tag.majorVersion),
      if (plain != null && plain.isNotEmpty)
        _buildUsltFrame(plain, tag.majorVersion),
    ];

    await _commitFrames(file, head.length, tag, frames);
  }


  /// Commits [frames] as the file's new tag, reusing the tag's own space when
  /// they fit.
  ///
  /// Extracted from [writeLyrics]: the fast path (overwrite the tag head in
  /// place) and the safe path (temp file + atomic rename) are the same
  /// whichever frames are being written.
  static Future<void> _commitFrames(
    File file,
    int originalLength,
    Id3Tag tag,
    List<Id3Frame> frames,
  ) async {
    final framesSize = frames.fold<int>(
      0,
      (sum, f) => sum + 10 + f.body.length,
    );

    // Fast path: the new tag fits where the old one sat, so the audio — which
    // is all but a few kilobytes of the file — never has to be rewritten. This
    // is what keeps repeated saves in the sync editor instant.
    final fitsInPlace =
        tag.audioOffset > 0 && !tag.hadFooter && framesSize <= tag.declaredSize;

    final newTag = Id3Tag.build(
      frames,
      majorVersion: tag.majorVersion,
      revision: tag.revision,
      bodySize: fitsInPlace ? tag.declaredSize : null,
      padding: _padding,
    );

    try {
      if (fitsInPlace) {
        await _overwriteHead(file, newTag);
      } else {
        await _rewriteFile(file, newTag, originalLength, tag.audioOffset);
      }
    } on FileSystemException catch (e) {
      throw Id3WriteException(_describeWriteFailure(e), e);
    }
  }

  /// Replaces the text metadata frames of [filePath] (title, artist, album,
  /// …) and optionally the cover art.
  ///
  /// Follows [TrackMetadata]'s contract: a null field is left untouched, an
  /// empty string removes the frame, a negative track/disc number drops that
  /// part of the pair. Every other frame is carried across untouched, and the
  /// tag keeps its original major version — the year goes in TYER on a v2.3
  /// tag and TDRC on a v2.4 one.
  ///
  /// M4A files are delegated to [M4aWriter.writeMetadata]; a container Musync
  /// can't edit is refused out loud. Throws [Id3WriteException] when the file
  /// can't be written — the original is left intact in every failure case,
  /// except the in-place fast path ([_overwriteHead]) which rewrites the head
  /// of the original file directly when the new tag is no larger than the
  /// old one. That path is only taken after the new head has been fully
  /// validated in memory, and its write is a single sequential pass, but it
  /// is not copy-then-rename: the head is re-read and compared afterwards,
  /// and a mismatch is reported as a failed write instead of silent success.
  static Future<void> writeMetadata(
    String filePath,
    TrackMetadata metadata,
  ) =>
      // Serialised per path, like [writeLyrics].
      _lockFor(filePath).synchronized(
        () => _writeMetadata(filePath, metadata),
      );

  static Future<void> _writeMetadata(
    String filePath,
    TrackMetadata metadata,
  ) async {
    final file = File(filePath);
    bool exists;
    try {
      exists = await file.exists();
    } on FileSystemException catch (e) {
      throw Id3WriteException('Fichier introuvable : $filePath', e);
    }
    if (!exists) {
      throw Id3WriteException('Fichier introuvable : $filePath');
    }

    final ({Uint8List bytes, int length}) head;
    try {
      head = await _readTagHead(file);
    } on FileSystemException catch (e) {
      throw Id3WriteException(
        'Lecture impossible : ${e.osError?.message ?? e.message}',
        e,
      );
    }
    final bytes = head.bytes;

    // Same naming-before-writing rule as [writeLyrics]: the container decides
    // which writer runs.
    final container = AudioContainerReader.detect(bytes);
    if (container == AudioContainer.mp4) {
      try {
        await M4aWriter.writeMetadata(filePath, metadata);
      } on M4aWriteException catch (e) {
        throw Id3WriteException(e.message, e.cause);
      } on FileSystemException catch (e) {
        // Voir _writeLyrics : les accès fichier de M4aWriter ne sont pas
        // convertis en M4aWriteException, ils doivent l'être ici.
        throw Id3WriteException(
          'Lecture impossible : ${e.osError?.message ?? e.message}',
          e,
        );
      }
      return;
    }
    if (!container.isWritable) {
      throw Id3WriteException(
        'Format non supporté : Musync ne peut pas modifier les tags d\'un '
        'fichier ${container.label}.',
      );
    }

    final tag = Id3Tag.parse(bytes) ?? Id3Tag.empty();
    if (tag.audioOffset > head.length) {
      throw Id3WriteException(
        'Tag ID3 corrompu (fichier tronqué) : '
        'impossible d\'y écrire des tags.',
      );
    }
    if (!tag.isSupported) {
      throw Id3WriteException(
        'Tag ID3v2.${tag.majorVersion} non pris en charge : '
        'impossible d\'y écrire des tags sans risque.',
      );
    }

    final majorVersion = tag.majorVersion;

    // A managed frame is dropped when its field is being rewritten; the new
    // frame is appended below. Untouched fields keep their frames verbatim,
    // in their original order.
    bool replaces(String id) {
      switch (id) {
        case 'TIT2':
          return metadata.title != null;
        case 'TPE1':
          return metadata.artist != null;
        case 'TALB':
          return metadata.album != null;
        case 'TPE2':
          return metadata.albumArtist != null;
        case 'TCON':
          return metadata.genre != null;
        case 'TYER':
        case 'TDRC':
          return metadata.year != null;
        case 'TRCK':
          return metadata.trackNumber != null || metadata.trackTotal != null;
        case 'TPOS':
          return metadata.discNumber != null || metadata.discTotal != null;
        case 'TCOM':
          return metadata.composer != null;
        case 'COMM':
          return metadata.comment != null;
        case 'APIC':
          return metadata.artwork != null;
        default:
          return false;
      }
    }

    final frames = <Id3Frame>[
      for (final frame in tag.frames)
        if (!replaces(frame.id)) frame,
    ];

    void setText(String? value, String id) {
      if (value == null || value.isEmpty) return;
      frames.add(_buildTextFrame(id, value, majorVersion));
    }

    setText(metadata.title, 'TIT2');
    setText(metadata.artist, 'TPE1');
    setText(metadata.album, 'TALB');
    setText(metadata.albumArtist, 'TPE2');
    setText(metadata.genre, 'TCON');
    // v2.3 predates TDRC; v2.4 deprecated TYER. The tag keeps its version, so
    // the year goes in the frame that version understands — and whichever
    // spelling was there is dropped with it, never duplicated.
    setText(metadata.year, majorVersion >= 4 ? 'TDRC' : 'TYER');
    setText(metadata.composer, 'TCOM');
    if (metadata.comment != null && metadata.comment!.isNotEmpty) {
      frames.add(_buildCommFrame(metadata.comment!, majorVersion));
    }

    final trackText = _composeNumberPair(
      metadata.trackNumber,
      metadata.trackTotal,
      _existingPair(tag, 'TRCK'),
    );
    if (trackText != null && trackText.isNotEmpty) {
      frames.add(_buildTextFrame('TRCK', trackText, majorVersion));
    }
    final discText = _composeNumberPair(
      metadata.discNumber,
      metadata.discTotal,
      _existingPair(tag, 'TPOS'),
    );
    if (discText != null && discText.isNotEmpty) {
      frames.add(_buildTextFrame('TPOS', discText, majorVersion));
    }

    // Replacing the cover drops every APIC frame and writes a single
    // front-cover one; an empty payload removes them all.
    final artwork = metadata.artwork;
    if (artwork != null && artwork.isNotEmpty) {
      frames.add(_buildApicFrame(artwork, majorVersion));
    }

    await _commitFrames(file, head.length, tag, frames);
  }

  /// Reads the current "n/m" pair of [frameId], so a number field the caller
  /// didn't touch falls back to the existing value.
  static (int?, int?) _existingPair(Id3Tag tag, String frameId) {
    final frame = tag.frameById(frameId);
    if (frame == null || frame.isOpaque) return (null, null);
    return _splitPair(_textOf(frame));
  }

  /// The decoded text of a text frame, without the encoding byte.
  static String? _textOf(Id3Frame frame) {
    final body = frame.decodedBody;
    if (body.isEmpty) return null;
    final encoding = body[0];
    final end = Id3Tag.findTerminator(body, 1, encoding);
    final slice = end == -1
        ? Uint8List.sublistView(body, 1)
        : Uint8List.sublistView(body, 1, end);
    final text = Id3Tag.decodeText(slice, encoding).trim();
    return text.isEmpty ? null : text;
  }

  static (int?, int?) _splitPair(String? text) {
    if (text == null) return (null, null);
    final parts = text.split('/');
    int? part(String s) {
      final trimmed = s.trim();
      return trimmed.isEmpty ? null : int.tryParse(trimmed);
    }

    return (part(parts[0]), parts.length > 1 ? part(parts[1]) : null);
  }

  /// Composes the "n/m" text for TRCK/TPOS.
  ///
  /// Both null means "leave the frame alone" (null). Otherwise the part the
  /// caller didn't set falls back to the existing frame's value, a negative
  /// part drops that part, and when the number doesn't survive the frame is
  /// removed (empty string): a total without a number is never written.
  /// TRCK's number is the mandatory part, the total only an optional
  /// extension ("4/9"), so "/N" would be off-grammar and strict parsers
  /// may reject it (décision J31, 2026-11-09, sur avis Claude : supprimer
  /// la frame plutôt que d'écrire "/N" ; le total seul n'a pas de valeur
  /// d'usage). The reader still tolerates "/12" on read, for files tagged
  /// elsewhere.
  static String? _composeNumberPair(
    int? number,
    int? total,
    (int?, int?) existing,
  ) {
    if (number == null && total == null) return null;
    final n = number == null ? existing.$1 : (number < 0 ? null : number);
    final t = total == null ? existing.$2 : (total < 0 ? null : total);
    if (n == null) return '';
    return t != null ? '$n/$t' : '$n';
  }

  /// A plain text frame: one encoding byte, then the text.
  static Id3Frame _buildTextFrame(String id, String text, int majorVersion) {
    final encoding = Id3Encoding.unicodeFor(majorVersion);
    final body = BytesBuilder(copy: false)
      ..addByte(encoding)
      ..add(Id3Tag.encodeText(text, encoding));
    return Id3Frame(id: id, body: body.toBytes(), majorVersion: majorVersion);
  }

  /// COMM: encoding, language, empty descriptor, terminator, then the text.
  static Id3Frame _buildCommFrame(String text, int majorVersion) {
    final encoding = Id3Encoding.unicodeFor(majorVersion);
    final body = BytesBuilder(copy: false)
      ..addByte(encoding)
      ..add(_language)
      ..add(List<int>.filled(Id3Encoding.terminatorLength(encoding), 0))
      ..add(Id3Tag.encodeText(text, encoding));
    return Id3Frame(
      id: 'COMM',
      body: body.toBytes(),
      majorVersion: majorVersion,
    );
  }

  /// APIC: latin-1 encoding, MIME, front-cover type, empty description, then
  /// the image bytes.
  static Id3Frame _buildApicFrame(Uint8List image, int majorVersion) {
    final body = BytesBuilder(copy: false)
      ..addByte(Id3Encoding.latin1)
      ..add(_imageMime(image).codeUnits)
      ..addByte(0)
      ..addByte(3) // front cover
      ..addByte(0) // empty description
      ..add(image);
    return Id3Frame(
      id: 'APIC',
      body: body.toBytes(),
      majorVersion: majorVersion,
    );
  }

  /// MIME from the magic bytes. PNG, JPEG, GIF, WebP and BMP are detected;
  /// anything unrecognised falls back to JPEG, which is what the overwhelming
  /// majority of embedded covers are — but a real GIF or WebP no longer goes
  /// out labelled `image/jpeg`.
  static String _imageMime(Uint8List image) {
    if (image.length >= 4 &&
        image[0] == 0x89 &&
        image[1] == 0x50 &&
        image[2] == 0x4E &&
        image[3] == 0x47) {
      return 'image/png';
    }
    if (image.length >= 3 &&
        image[0] == 0xFF &&
        image[1] == 0xD8 &&
        image[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (image.length >= 4 &&
        image[0] == 0x47 &&
        image[1] == 0x49 &&
        image[2] == 0x46 &&
        image[3] == 0x38) {
      return 'image/gif';
    }
    if (image.length >= 12 &&
        image[0] == 0x52 &&
        image[1] == 0x49 &&
        image[2] == 0x46 &&
        image[3] == 0x46 &&
        image[8] == 0x57 &&
        image[9] == 0x45 &&
        image[10] == 0x42 &&
        image[11] == 0x50) {
      return 'image/webp';
    }
    if (image.length >= 2 && image[0] == 0x42 && image[1] == 0x4D) {
      return 'image/bmp';
    }
    return 'image/jpeg';
  }
  /// Overwrites the tag region without touching the audio behind it, then
  /// verifies the write by re-reading the head and comparing it byte for
  /// byte. The fast path has no copy to fall back on, so a short or torn
  /// write must surface as a failure here, not as a success the caller
  /// believes.
  static Future<void> _overwriteHead(File file, Uint8List newTag) async {
    // FileMode.append is the only writable mode that doesn't truncate.
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.setPosition(0);
      await handle.writeFrom(newTag);
      await handle.flush();
    } on FileSystemException catch (e) {
      // Past this point the original head may be half overwritten.
      throw Id3PartialWriteException(
        'Écriture interrompue en cours de route : le tag peut être abîmé.',
        e,
      );
    } finally {
      await handle.close();
    }
    final RandomAccessFile check;
    try {
      check = await file.open(mode: FileMode.read);
    } on FileSystemException catch (e) {
      // Written, but unverifiable: the file has changed either way.
      throw Id3PartialWriteException(
        'Vérification après écriture impossible : le fichier n’a pas pu être '
        'relu.',
        e,
      );
    }
    try {
      await check.setPosition(0);
      final written = await check.read(newTag.length);
      if (!_bytesEqual(written, newTag)) {
        throw const Id3PartialWriteException(
          'Vérification après écriture impossible : la tête du tag relue ne '
          'correspond pas à ce qui a été écrit.',
        );
      }
    } on FileSystemException catch (e) {
      throw Id3PartialWriteException(
        'Vérification après écriture impossible : le fichier n’a pas pu être '
        'relu.',
        e,
      );
    } finally {
      await check.close();
    }
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Writes tag + audio to a sibling temp file, then swaps it in.
  ///
  /// Going via a temp file means an interrupted write leaves the original
  /// intact rather than a half-written track. The temp name carries a
  /// timestamp and a random suffix: a fixed name meant two concurrent writes
  /// on the same track opened and truncated the same temp, and the second
  /// rename found its source gone.
  /// Streams only the tag bytes into memory, not the whole audio payload.
  /// A 300 MB song with a 4 KB ID3 tag must never allocate 300 MB just to
  /// update its lyrics. Malformed oversized tags are refused before allocation.
  static Future<({Uint8List bytes, int length})> _readTagHead(File file) async {
    final reader = await file.open(mode: FileMode.read);
    try {
      final length = await reader.length();
      final prefix = await reader.read(AudioContainerReader.headerBytes);
      if (prefix.length < 10 ||
          prefix[0] != 0x49 || prefix[1] != 0x44 || prefix[2] != 0x33) {
        return (bytes: Uint8List.fromList(prefix), length: length);
      }
      // The synchsafe ID3 header encodes up to 256 MB. An enormous or
      // corrupted header must not make a tag-edit operation run out of RAM.
      const maxTagBytes = 64 * 1024 * 1024;
      final declared = Id3Tag.readSynchsafe(prefix, 6);
      final footer = prefix[3] >= 4 && (prefix[5] & 0x10) != 0;
      final total = 10 + declared + (footer ? 10 : 0);
      if (total > maxTagBytes) {
        throw const Id3WriteException(
          'Tag ID3 trop volumineux (> 64 Mo) : écriture refusée.',
        );
      }
      // A truncated tag is rejected by the caller against the true file
      // length, rather than allocating the missing bytes.
      await reader.setPosition(0);
      final bytes = await reader.read(min(total, length));
      return (bytes: bytes, length: length);
    } finally {
      await reader.close();
    }
  }

  /// Copy with bounded memory; only swap once the new file is verified.
  /// The original is left untouched on write errors or a short copy.
  static Future<void> _rewriteFile(
    File file,
    Uint8List newTag,
    int originalLength,
    int audioOffset,
  ) async {
    await _deleteStaleTemps(file);
    final temp = File(_uniqueTempPath(file));
    const chunkSize = 256 * 1024;
    try {
      final source = await file.open(mode: FileMode.read);
      try {
        final output = await temp.open(mode: FileMode.write);
        try {
          await source.setPosition(audioOffset);
          await output.writeFrom(newTag);
          var remaining = originalLength - audioOffset;
          while (remaining > 0) {
            final chunk = await source.read(min(chunkSize, remaining));
            if (chunk.isEmpty) {
              throw const Id3WriteException(
                'Lecture incomplète pendant la copie des données audio.',
              );
            }
            await output.writeFrom(chunk);
            remaining -= chunk.length;
          }
          await output.flush();
        } finally {
          await output.close();
        }
      } finally {
        await source.close();
      }
      // Compare source and destination audio byte-for-byte, in bounded
      // chunks. A hash alone would permit collisions and miss short copies.
      // Check the tag as well, and detect a source size change before rename.
      if (await file.length() != originalLength ||
          await temp.length() != newTag.length + originalLength - audioOffset) {
        throw const Id3WriteException(
          'Taille modifiée pendant la copie : original préservé.',
        );
      }
      final verificationSource = await file.open(mode: FileMode.read);
      try {
        final output = await temp.open(mode: FileMode.read);
        try {
          if (!_bytesEqual(await output.read(newTag.length), newTag)) {
            throw const Id3WriteException('Tag temporaire non conforme.');
          }
          await verificationSource.setPosition(audioOffset);
          var remaining = originalLength - audioOffset;
          while (remaining > 0) {
            final n = min(chunkSize, remaining);
            final before = await verificationSource.read(n);
            final after = await output.read(n);
            if (before.isEmpty || !_bytesEqual(before, after)) {
              throw const Id3WriteException(
                'Copie audio non conforme : original préservé.',
              );
            }
            remaining -= before.length;
          }
        } finally {
          await output.close();
        }
      } finally {
        await verificationSource.close();
      }
      await swapInto(temp, file.path);
    } catch (_) {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } on FileSystemException {
          // Best effort — the original is untouched either way.
        }
      }
      rethrow;
    }
  }

  /// A temp name no other write can share: the path plus a timestamp and
  /// a random suffix, ending in `.musync.tmp`.
  static String _uniqueTempPath(File file) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final rand = Random().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '${file.path}.$stamp-$rand.musync.tmp';
  }

  /// Deletes temp files of earlier writes on this track that a kill or crash
  /// left behind. Only files older than ten minutes are touched — a live
  /// write never takes that long, and the per-path lock already serialises
  /// writes from this process. Best effort: a leftover temp is harmless, and
  /// a cleanup failure must not fail the write itself. The fixed
  /// `<path>.musync.tmp` name of older versions matches the same pattern and
  /// is cleaned up too.
  static Future<void> _deleteStaleTemps(File file) async {
    try {
      final parent = file.parent;
      if (!await parent.exists()) return;
      final prefix = '${file.path}.';
      const suffix = '.musync.tmp';
      final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
      await for (final entity in parent.list()) {
        final path = entity.path;
        if (!path.startsWith(prefix) || !path.endsWith(suffix)) continue;
        try {
          if ((await entity.stat()).modified.isBefore(cutoff)) {
            await entity.delete();
          }
        } on FileSystemException {
          // Best effort — one orphan more or less changes nothing.
        }
      }
    } catch (_) {
      // Best effort — the write goes ahead regardless.
    }
  }

  /// Turns an OS error into something the user can act on.
  ///
  /// Every one of these is a situation only they can resolve, and the raw
  /// message ("Errno = 28") tells them nothing about which. Naming the cause is
  /// the difference between "the app is broken" and "the phone is full".
  static String _describeWriteFailure(FileSystemException e) {
    return switch (e.osError?.errorCode) {
      // Scoped storage's answer for a file the app can read but has no write
      // grant on — by far the most common failure here.
      13 || 1 =>
        'Écriture refusée par Android. Autorisez l\'accès à tous les fichiers '
            'pour que Musync puisse modifier les tags.',

      // ENOSPC. The rewrite path needs room for a second copy of the track
      // before the rename swaps it in, so this can happen on a phone that still
      // looks like it has a little space left.
      28 =>
        'Espace insuffisant sur l\'appareil. L\'enregistrement écrit une copie '
            'temporaire du morceau avant de la substituer à l\'original, il '
            'faut donc brièvement deux fois sa taille.',

      // EROFS — an SD card mounted read-only, usually.
      30 =>
        'Ce support est en lecture seule. Le fichier ne peut pas être modifié '
            'là où il se trouve.',

      // ETXTBSY / EBUSY.
      16 || 26 =>
        'Le fichier est utilisé par une autre application. Fermez-la et '
            'réessayez.',

      // ENOENT, between the existence check and the write.
      2 =>
        'Le fichier a disparu pendant l\'enregistrement. Relancez l\'analyse '
            'de la bibliothèque.',

      _ => 'Écriture impossible : ${e.osError?.message ?? e.message}',
    };
  }

  /// Decides what goes into the plain frame.
  ///
  /// The rule, in one line: whenever there are timings, the plain frame carries
  /// them. Whether that text comes from the caller or is derived here depends
  /// only on whether the caller's already has them.
  ///
  /// The LRC test mirrors the one [Id3Reader] applies on the way back in, which
  /// is what keeps writing and reading symmetrical — a file Musync writes is a
  /// file Musync reads back the same way.
  static UnsyncedLyrics? _plainFrameFor(
    SyncedLyrics? synced,
    UnsyncedLyrics? unsynced,
  ) {
    if (synced == null || synced.isEmpty) return unsynced;
    if (unsynced == null || unsynced.isEmpty) {
      return UnsyncedLyrics(synced.toLrc());
    }

    final alreadyTimed = LrcParser.parse(unsynced.text).isNotEmpty;
    return alreadyTimed ? unsynced : UnsyncedLyrics(synced.toLrc());
  }

  // ── Frame construction ──

  /// SYLT: encoding, language, timestamp format, content type, empty
  /// descriptor, then `<text><terminator><timestamp>` per line.
  static Id3Frame _buildSyltFrame(SyncedLyrics lyrics, int majorVersion) {
    final encoding = Id3Encoding.unicodeFor(majorVersion);
    final terminator = List<int>.filled(
      Id3Encoding.terminatorLength(encoding),
      0,
    );

    final body = BytesBuilder(copy: false)
      ..addByte(encoding)
      ..add(_language)
      ..addByte(2) // timestamps in milliseconds
      ..addByte(1) // content type: lyrics
      ..add(terminator); // empty content descriptor

    for (final line in lyrics.lines) {
      // Invariant : SyncedLyrics ne contient que des lignes calées (les
      // non-calées sont écartées dans son constructeur, et `lines` est
      // non modifiable) — c'est ce qui rend le `!` sur `timestamp` sûr ici.
      // L'assert protège le site d'appel si un futur chemin construisait
      // des lignes autrement ; en release, le comportement est inchangé.
      assert(
        line.timestamp != null,
        'SyncedLyrics ne doit contenir que des lignes calées',
      );
      body
        // The leading newline is what marks a syllable as starting a new line.
        // SYLT carries no other notion of line breaks, so without it a player
        // sees one unbroken run of syllables: Musicolet fell back to the plain
        // USLT text and showed the track as unsynchronised, even though the
        // timings were right there. Id3Reader already strips this on the way
        // back in — the writer simply never emitted it.
        ..add(Id3Tag.encodeText('\n${line.text}', encoding))
        ..add(terminator)
        // Non-null by construction: SyncedLyrics drops untimed lines on the way
        // in, which is how a `[Refrain]` marker stays in USLT without ever
        // becoming a SYLT entry.
        ..add(
          Id3Tag.encodeBigEndian(
            line.timestamp!.inMilliseconds.clamp(0, 0x7FFFFFFF),
          ),
        );
    }

    return Id3Frame(
      id: 'SYLT',
      body: body.toBytes(),
      majorVersion: majorVersion,
    );
  }

  /// USLT: encoding, language, empty descriptor, then the whole text.
  static Id3Frame _buildUsltFrame(UnsyncedLyrics lyrics, int majorVersion) {
    final encoding = Id3Encoding.unicodeFor(majorVersion);
    final body = BytesBuilder(copy: false)
      ..addByte(encoding)
      ..add(_language)
      ..add(List<int>.filled(Id3Encoding.terminatorLength(encoding), 0))
      ..add(Id3Tag.encodeText(lyrics.text, encoding));

    return Id3Frame(
      id: 'USLT',
      body: body.toBytes(),
      majorVersion: majorVersion,
    );
  }
}
