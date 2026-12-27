/// Trouver la pochette d'un morceau en ligne : Deezer puis iTunes, deux
/// catalogues publics sans clé d'API. Le candidat doit porter le même
/// titre et le même artiste (même barème que les paroles) : mieux vaut pas
/// de pochette qu'une pochette d'un autre morceau.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:musync/core/app_info.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/lyrics/data/lyrics_confidence.dart';

/// Score minimal (barème des paroles, sans bonus de synchro) : titre et
/// artiste identiques, ou titre identique, artiste proche et durée juste.
const double kCoverMinScore = 0.65;

/// Une pochette au-delà est refusée : rien à faire dans un tag.
const int kCoverMaxBytes = 5 * 1024 * 1024;

/// Ce qu'un catalogue propose pour un morceau.
class CoverCandidate {
  final String source;
  final String title;
  final String artist;
  final String? album;
  final int? durationMs;
  final Uri imageUrl;

  const CoverCandidate({
    required this.source,
    required this.title,
    required this.artist,
    required this.imageUrl,
    this.album,
    this.durationMs,
  });
}

/// Une pochette trouvée, téléchargée et vérifiée.
class FoundCover {
  final CoverCandidate candidate;
  final Uint8List bytes;
  final double score;

  const FoundCover({
    required this.candidate,
    required this.bytes,
    required this.score,
  });
}

/// Vrai quand [bytes] commence comme un JPEG ou un PNG — ce que les
/// catalogues servent, et ce que les lecteurs savent afficher en tag.
bool looksLikeCoverImage(List<int> bytes) {
  if (bytes.length < 4) return false;
  final jpeg = bytes[0] == 0xFF && bytes[1] == 0xD8;
  final png = bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47;
  return jpeg || png;
}

class CoverArtSearch {
  final http.Client client;
  static const Duration _timeout = Duration(seconds: 15);
  static const Map<String, String> _headers = {
    'User-Agent': '${AppInfo.name}/${AppInfo.version}',
  };

  const CoverArtSearch(this.client);

  /// La meilleure pochette pour « [title] » de [artist], ou null.
  Future<FoundCover?> find({
    required String title,
    required String artist,
    int? durationMs,
  }) async {
    if (title.trim().isEmpty || artist.trim().isEmpty) return null;
    final candidates = <CoverCandidate>[
      ...await _safely(() => _deezer(title, artist)),
      ...await _safely(() => _itunes(title, artist)),
    ];
    final ranked = <({CoverCandidate c, double score})>[
      for (final c in candidates)
        (
          c: c,
          score: scoreLyricsCandidate(
            candidateTitle: c.title,
            candidateArtist: c.artist,
            candidateDurationMs: c.durationMs,
            candidateHasSynced: false,
            queryTitle: title,
            queryArtist: artist,
            queryDurationMs: durationMs,
          ).total,
        ),
    ]..sort((a, b) => b.score.compareTo(a.score));
    for (final r in ranked) {
      if (r.score < kCoverMinScore) break;
      final bytes = await _download(r.c.imageUrl);
      if (bytes != null) {
        return FoundCover(candidate: r.c, bytes: bytes, score: r.score);
      }
    }
    return null;
  }

  Future<List<CoverCandidate>> _safely(
    Future<List<CoverCandidate>> Function() search,
  ) async {
    try {
      return await search();
    } on Exception catch (e) {
      DebugLog.instance.info('Pochette', 'Recherche en ligne impossible : $e');
      return const [];
    }
  }

  Future<Object?> _getJson(Uri uri) async {
    final response = await client.get(uri, headers: _headers).timeout(_timeout);
    if (response.statusCode != 200) return null;
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<List<CoverCandidate>> _deezer(String title, String artist) async {
    final body = await _getJson(
      Uri.https('api.deezer.com', '/search', {
        'q': 'artist:"$artist" track:"$title"',
        'limit': '10',
      }),
    );
    final data = body is Map ? body['data'] : null;
    if (data is! List) return const [];
    return [
      for (final item in data)
        ?_deezerCandidate(item),
    ];
  }

  static CoverCandidate? _deezerCandidate(Object? item) {
    if (item is! Map) return null;
    final album = item['album'];
    final artist = item['artist'];
    if (album is! Map || artist is! Map) return null;
    final url = _httpsUrl('${album['cover_xl'] ?? ''}');
    if (url == null) return null;
    final seconds = item['duration'];
    return CoverCandidate(
      source: 'Deezer',
      title: '${item['title'] ?? ''}',
      artist: '${artist['name'] ?? ''}',
      album: '${album['title'] ?? ''}',
      durationMs: seconds is num ? (seconds * 1000).round() : null,
      imageUrl: url,
    );
  }

  static Uri? _httpsUrl(String raw) {
    final url = Uri.tryParse(raw);
    return url != null && url.isScheme('https') && url.host.isNotEmpty
        ? url
        : null;
  }

  Future<List<CoverCandidate>> _itunes(String title, String artist) async {
    final body = await _getJson(
      Uri.https('itunes.apple.com', '/search', {
        'term': '$artist $title',
        'media': 'music',
        'entity': 'song',
        'limit': '10',
      }),
    );
    final results = body is Map ? body['results'] : null;
    if (results is! List) return const [];
    return [
      for (final item in results)
        ?_itunesCandidate(item),
    ];
  }

  static CoverCandidate? _itunesCandidate(Object? item) {
    if (item is! Map) return null;
    // 100 px by default; the same path serves 600 px.
    final url = _httpsUrl(
      '${item['artworkUrl100'] ?? ''}'.replaceFirst('100x100bb', '600x600bb'),
    );
    if (url == null) return null;
    final millis = item['trackTimeMillis'];
    return CoverCandidate(
      source: 'iTunes',
      title: '${item['trackName'] ?? ''}',
      artist: '${item['artistName'] ?? ''}',
      album: '${item['collectionName'] ?? ''}',
      durationMs: millis is num ? millis.round() : null,
      imageUrl: url,
    );
  }

  Future<Uint8List?> _download(Uri url) async {
    try {
      final response =
          await client.get(url, headers: _headers).timeout(_timeout);
      final bytes = response.bodyBytes;
      if (response.statusCode != 200 ||
          bytes.length > kCoverMaxBytes ||
          !looksLikeCoverImage(bytes)) {
        return null;
      }
      return bytes;
    } on Exception catch (e) {
      DebugLog.instance.info('Pochette', 'Téléchargement impossible : $e');
      return null;
    }
  }
}
