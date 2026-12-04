// Reformulation par l'IA quand la recherche de paroles ne donne rien de
// sûr : quand elle est tentée, ce qu'elle peut écrire, et ce qu'elle ne
// doit jamais changer.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/id3/tag_backup.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/ai_filename_reader.dart';
import 'package:musync/features/lyrics/data/ai_lyrics_finder.dart';
import 'package:musync/features/lyrics/data/ai_lyrics_reformulator.dart';
import 'package:musync/features/lyrics/data/filename_guess.dart';
import 'package:musync/features/lyrics/data/lyrics_mismatch_store.dart';
import 'package:musync/features/lyrics/data/lyrics_provenance.dart';
import 'package:musync/features/lyrics/data/lyrics_query_resolver.dart';
import 'package:musync/features/lyrics/data/lyrics_repository.dart';
import 'package:musync/features/lyrics/data/providers/lyrics_provider_interface.dart';
import 'package:musync/features/settings/data/ai_provider_config.dart';

const _tagTitle = 'Titre (Clip officiel) feat. Untel';

LyricsSearchResult _hit({int? durationMs = 180000, bool wordTimed = false}) =>
    LyricsSearchResult(
      source: 'LRCLIB',
      title: 'Titre',
      artist: 'Artiste',
      syncedLyrics: SyncedLyrics([
        LyricLine(
          timestamp: const Duration(seconds: 1),
          text: 'Vraies paroles',
          words: wordTimed
              ? const [
                  LyricWord(
                    start: Duration(seconds: 1),
                    duration: Duration(milliseconds: 500),
                    text: 'Vraies',
                  ),
                ]
              : const [],
        ),
      ]),
      confidence: 0,
      trackId: 7,
      durationMs: durationMs,
    );

class _Repo extends LyricsRepository {
  _Repo() : super(sources: const []);

  Map<String, List<LyricsSearchResult>> byTitle = {};
  bool fail = false;
  final List<String> searched = [];
  final Map<String, LyricsPair> files = {};
  int embedded = 0;

  @override
  Future<List<LyricsSearchResult>> searchAll({
    required String title,
    required String artist,
    String? album,
    int? durationMs,
    FilenameGuess? filenameGuess,
  }) async {
    searched.add(title);
    if (fail) throw const SocketException('hors ligne');
    return byTitle[title] ?? const [];
  }

  @override
  Future<LyricsPair> readLyrics(String filePath) async =>
      files[filePath] ?? (synced: null, unsynced: null);

  @override
  Future<void> embedLyrics(
    String filePath, {
    SyncedLyrics? synced,
    UnsyncedLyrics? unsynced,
    bool alignToExisting = false,
  }) async {
    embedded++;
    files[filePath] = (synced: synced, unsynced: unsynced);
  }
}

FilenameGuess _noGuess(String _) => (artist: '', title: '');

void main() {
  late Directory tmp;
  late _Repo repo;
  late List<List<LyricsQuery>> asked;
  late Future<List<LyricsQuery>> Function(Song, List<LyricsQuery>) reword;

  LyricsQuery q(String title) =>
      LyricsQuery(title: title, artist: 'Artiste', origin: LyricsQueryOrigin.ai);

  AiLyricsFinder finder() {
    final root = Directory('${tmp.path}/support')..createSync(recursive: true);
    return AiLyricsFinder(
      repository: repo,
      resolver: const LyricsQueryResolver(parseFilename: _noGuess),
      provenance: LyricsProvenanceStore(root: root),
      backups: TagBackupStore(root: root),
      mismatchStore: LyricsMismatchStore(root: root),
      fileChanged: (_) {},
      hasWriteAccess: () async => true,
      reword: (song, tried) {
        asked.add(tried);
        return reword(song, tried);
      },
    );
  }

  Future<Song> song() async {
    final file = File('${tmp.path}/1.mp3');
    await file.create();
    return Song(
      id: 1,
      title: _tagTitle,
      artist: 'Artiste',
      album: '',
      duration: 180000,
      filePath: file.path,
    );
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('lyrics_reword_');
    repo = _Repo();
    asked = [];
    reword = (_, _) async => [q('Titre')];
  });
  tearDown(() => tmp.delete(recursive: true));

  test('rien de sûr → reformulée, durée concordante → intégrée et dit',
      () async {
    repo.byTitle['Titre'] = [_hit()];
    final r = await finder().findFor(
      await song(),
      explicit: true,
      reformulate: true,
    );
    expect(asked, hasLength(1));
    expect(asked.single.single.title, _tagTitle);
    expect(r.verdict, LyricsFindVerdict.integrated);
    expect(repo.embedded, 1);
    expect(r.queriedTitle, 'Titre');
    expect(r.viaFilename, isFalse);
    expect(r.note, contains('Trouvées en cherchant « Titre » — Artiste'));
  });

  test('durée non concordante : plafonnée, proposée, jamais écrite',
      () async {
    // 0,35 + 0,30 + 0,07 (durée lâche) + 0,05 + 0,05 = 0,82 sans plafond.
    repo.byTitle['Titre'] = [_hit(durationMs: 186000, wordTimed: true)];
    final r = await finder().findFor(
      await song(),
      explicit: true,
      reformulate: true,
    );
    expect(r.verdict, LyricsFindVerdict.needsChoice);
    expect(r.bestConfidence, kRewordedUnconfirmedCap);
    expect(repo.embedded, 0);
  });

  test('déjà sûr à la première recherche : pas d’appel à l’IA', () async {
    // Un candidat qui porte exactement le titre des tags : sûr d'emblée.
    repo.byTitle[_tagTitle] = [
      LyricsSearchResult(
        source: 'LRCLIB',
        title: _tagTitle,
        artist: 'Artiste',
        syncedLyrics: _hit().syncedLyrics,
        confidence: 0,
        durationMs: 180000,
      ),
    ];
    final r = await finder().findFor(
      await song(),
      explicit: true,
      reformulate: true,
    );
    expect(r.verdict, LyricsFindVerdict.integrated);
    expect(asked, isEmpty);
  });

  test('sans reformulate (balayage, vérification) : pas d’appel', () async {
    repo.byTitle['Titre'] = [_hit()];
    final r = await finder().findFor(await song(), explicit: true);
    expect(asked, isEmpty);
    expect(r.verdict, LyricsFindVerdict.notFound);
  });

  test('sources injoignables : pas d’appel', () async {
    repo.fail = true;
    final r = await finder().findFor(
      await song(),
      explicit: true,
      reformulate: true,
    );
    expect(asked, isEmpty);
    expect(r.searchesFailed, isTrue);
  });

  test('l’IA échoue : le résultat reste celui de la première recherche',
      () async {
    reword = (_, _) async => throw const SocketException('quota');
    final r = await finder().findFor(
      await song(),
      explicit: true,
      reformulate: true,
    );
    expect(asked, hasLength(1));
    expect(r.verdict, LyricsFindVerdict.notFound);
  });

  test('une requête déjà tentée n’est pas relancée', () async {
    reword = (_, tried) async => [...tried];
    await finder().findFor(await song(), explicit: true, reformulate: true);
    expect(repo.searched, [_tagTitle]);
  });

  group('réponse du modèle', () {
    final tried = [
      const LyricsQuery(
        title: 'Déjà',
        artist: 'Artiste',
        origin: LyricsQueryOrigin.tags,
      ),
    ];

    test('au plus 3, titre non vide, sans doublon ni requête tentée', () {
      final out = parseRewordedQueries({
        'queries': [
          {'title': 'deja', 'artist': 'artiste'},
          {'title': '', 'artist': 'X'},
          {'title': 'A', 'artist': 'X'},
          {'title': 'a', 'artist': 'x'},
          {'title': 'B'},
          {'title': 'x' * 200, 'artist': 'X'},
          {'title': 'C', 'artist': 'X'},
          {'title': 'D', 'artist': 'X'},
        ],
      }, tried);
      expect([for (final q in out) q.title], ['A', 'B', 'C']);
      expect(out.first.origin, LyricsQueryOrigin.ai);
    });

    test('forme inattendue : rien', () {
      expect(parseRewordedQueries({'queries': 'non'}, tried), isEmpty);
      expect(parseRewordedQueries({}, tried), isEmpty);
    });

    test('le message donne fichier, tags, durée et recherches faites', () {
      final msg = lyricsRewordMessage(
        const Song(
          id: 1,
          title: 'T',
          artist: 'A',
          album: 'B',
          duration: 125000,
          filePath: '/m/01 - a - t.mp3',
        ),
        tried,
      );
      expect(msg, contains('Fichier : 01 - a - t.mp3'));
      expect(msg, contains('Durée : 2 min 5 s'));
      expect(msg, contains('- « Déjà » — Artiste'));
    });
  });

  test('le reformulateur passe au modèle suivant quand un modèle échoue',
      () async {
    final sent = <Map<String, Object?>>[];
    var calls = 0;
    final reader = AiFilenameReader(
      client: MockClient((request) async {
        calls++;
        if (calls == 1) return http.Response('', 500);
        sent.add(jsonDecode(request.body) as Map<String, Object?>);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content':
                      '{"queries": [{"title": "Titre", "artist": "Artiste"}]}',
                },
              },
            ],
          }),
          200,
        );
      }),
    );
    AiProviderConfig provider(String id) => AiProviderConfig(
      id: id,
      name: id,
      kind: AiProviderKind.openAiCompatible,
      baseUrl: defaultBaseUrlFor(AiProviderKind.openAiCompatible),
      model: 'm',
      apiKey: 'k',
    );
    final out = await AiLyricsReformulator(reader).reword(
      settings: AiSettings(providers: [provider('a'), provider('b')]),
      song: await song(),
      tried: const [],
    );
    expect([for (final q in out) q.title], ['Titre']);
    final messages = sent.single['messages'] as List;
    expect((messages.first as Map)['content'], kLyricsRewordInstruction);
    expect(kLyricsRewordInstruction, contains('JSON'));
  });
}
