// Corrections lots G/K (scan DeepSeek) sur les outils de paroles :
// invalidation après écriture (G55), scope validé (K61), pluriel (K62),
// describeAction bornée comme execute (K63).
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/id3/tag_backup.dart';
import 'package:musync/features/ai_assistant/data/ai_tool.dart';
import 'package:musync/features/ai_assistant/data/tools/lyrics_tools.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/lyrics/data/ai_lyrics_finder.dart';
import 'package:musync/features/lyrics/data/filename_guess.dart';
import 'package:musync/features/lyrics/data/lyrics_mismatch_store.dart';
import 'package:musync/features/lyrics/data/lyrics_provenance.dart';
import 'package:musync/features/lyrics/data/lyrics_query_resolver.dart';
import 'package:musync/features/lyrics/data/lyrics_repository.dart';
import 'package:musync/features/lyrics/data/providers/lyrics_provider_interface.dart';
import 'package:musync/features/lyrics/providers/search_provider.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/settings/providers/backup_provider.dart';

Song _song() => Song(
  id: 1,
  title: 'Titre',
  artist: 'Artiste',
  album: '',
  duration: 180000,
  filePath: '/musique/1.mp3',
);

/// Faux lecteur : le morceau en cours est une variable, pas just_audio.
class _FakePlayer extends AudioPlayerService {
  Song? current;

  @override
  Song? get currentSong => current;
}

class _FakeRepo extends LyricsRepository {
  _FakeRepo() : super(sources: const []);

  int embeds = 0;

  /// Paroles « écrites » par le dernier `embedLyrics`, comme le ferait
  /// un vrai fichier : la relecture après écriture les retrouve.
  SyncedLyrics? writtenSynced;
  UnsyncedLyrics? writtenUnsynced;
  bool _written = false;

  /// Texte du hit rendu : 'Une' par défaut, comme les paroles déjà dans
  /// le fichier — l'idempotence garde l'existant identique.
  String hitText = 'Une';

  /// Paroles déjà dans le fichier, lues par `readLyrics`. Vrai par
  /// défaut ('Une' calée) ; le test G55 le met à faux — un candidat
  /// ligne à ligne ne remplace plus des paroles calées existantes
  /// (règle du 2026-11-12 : seul le mot à mot réécrit), donc l'écriture
  /// que G55 vérifie n'a lieu que sans paroles existantes.
  bool hasExisting = true;

  @override
  Future<List<LyricsSearchResult>> searchAll({
    required String title,
    required String artist,
    String? album,
    int? durationMs,
    FilenameGuess? filenameGuess,
  }) async => [
    LyricsSearchResult(
      source: 'fake',
      title: title,
      artist: artist,
      syncedLyrics: SyncedLyrics([
        LyricLine(timestamp: const Duration(seconds: 1), text: hitText),
      ]),
      confidence: 0.9,
      // Durée calée sur le morceau : le finder rescore à 0,85 (titre
      // 0,35 + artiste 0,30 + durée 0,15 + synchro 0,05), au-dessus du
      // seuil 0,80 — sinon fetch_lyrics ne fait que proposer.
      durationMs: 180000,
    ),
  ];

  @override
  Future<void> embedLyrics(
    String filePath, {
    SyncedLyrics? synced,
    UnsyncedLyrics? unsynced,
    bool alignToExisting = false,
  }) async {
    embeds++;
    writtenSynced = synced;
    writtenUnsynced = unsynced;
    _written = true;
  }

  @override
  Future<LyricsPair> readLyrics(String filePath) async {
    // Après une écriture, la relecture retrouve ce qui vient d'être
    // écrit — comme un vrai fichier.
    if (_written) {
      return (synced: writtenSynced, unsynced: writtenUnsynced);
    }
    return hasExisting
        ? (
            synced: SyncedLyrics([
              const LyricLine(timestamp: Duration(seconds: 1), text: 'Une'),
            ]),
            unsynced: null,
          )
        : (synced: null, unsynced: null);
  }
}

FilenameGuess _noGuess(String _) => (artist: '', title: '');

final _refProbe = Provider<Ref>((ref) => ref);

AiToolContext _ctx(Ref ref) => AiToolContext(
  ref: ref,
  runTool: (_, _) async => AiToolResult.fail('non'),
  hasTool: (_) => false,
  requiresConfirmation: (_) => false,
);

void main() {
  // Le faux lecteur construit un vrai AudioPlayerService, dont le
  // constructeur touche aux method channels : sans binding, la
  // construction lève avant même le premier test.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('G55 — invalidation après écriture', () {
    test('fetch_lyrics invalide aussi le statut et le groupement', () async {
      // Le finder n'écrit que si la sauvegarde réussit : il faut un vrai
      // fichier, et un hit différent des paroles déjà dans le fichier
      // (sinon l'idempotence garde l'existant sans écrire).
      final dir = await Directory.systemTemp.createTemp('g55_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/1.mp3')..createSync();
      final song = Song(
        id: 1,
        title: 'Titre',
        artist: 'Artiste',
        album: '',
        duration: 180000,
        filePath: file.path,
      );
      final player = _FakePlayer()..current = song;
      final repo = _FakeRepo()
        ..hitText = 'Deux'
        ..hasExisting = false;
      final support = Directory('${dir.path}/support')..createSync();
      var statusBuilds = 0;
      var groupingBuilds = 0;
      final container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(player),
          lyricsRepositoryProvider.overrideWithValue(repo),
          aiLyricsFinderProvider.overrideWithValue(
            AiLyricsFinder(
              repository: repo,
              resolver: const LyricsQueryResolver(
                parseFilename: _noGuess,
              ),
              provenance: LyricsProvenanceStore(root: support),
              backups: TagBackupStore(root: support),
              mismatchStore: LyricsMismatchStore(root: support),
              fileChanged: (_) {},
              hasWriteAccess: () async => true,
            ),
          ),
          lyricsStatusProvider.overrideWith((ref) async {
            statusBuilds++;
            return <String, LyricsStatus>{};
          }),
          songsByStatusProvider.overrideWith((ref) {
            groupingBuilds++;
            return const AsyncValue<Map<LyricsStatus, List<Song>>>.loading();
          }),
        ],
      );
      addTearDown(container.dispose);
      final ctx = _ctx(container.read(_refProbe));

      await container.read(lyricsStatusProvider.future);
      container.read(songsByStatusProvider);
      expect(statusBuilds, 1);
      expect(groupingBuilds, 1);

      final result = await const FetchLyricsTool().execute(ctx, {});
      expect(result.ok, isTrue);
      expect(repo.embeds, 1);

      await container.read(lyricsStatusProvider.future);
      container.read(songsByStatusProvider);
      expect(
        statusBuilds,
        2,
        reason: 'lyricsStatusProvider non invalidé après écriture',
      );
      expect(
        groupingBuilds,
        2,
        reason: 'songsByStatusProvider non invalidé après écriture',
      );
    });
  });

  group('K61 — scope validé', () {
    test('un scope inconnu est refusé, pas rabattu sur current', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final ctx = _ctx(container.read(_refProbe));
      for (final tool in [
        const TrimEmptyLastLyricLineTool(),
        const CleanLyricsTool(),
        const ShiftLyricsTimestampsTool(),
        const RemoveLyricsTool(),
      ]) {
        await expectLater(
          tool.describeAction(ctx, {'scope': 'bogus', 'milliseconds': 100}),
          throwsA(isA<AiToolArgError>()),
        );
      }
    });

    test('execute refuse aussi le scope inconnu', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final ctx = _ctx(container.read(_refProbe));
      await expectLater(
        const RemoveLyricsTool().execute(ctx, {'scope': 'All'}),
        throwsA(isA<AiToolArgError>()),
      );
    });

    test('les scopes valides passent la validation', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final ctx = _ctx(container.read(_refProbe));
      // 'current' sans morceau en cours : l'erreur porte sur l'absence
      // de morceau, pas sur le scope — la validation a laissé passer.
      await expectLater(
        const TrimEmptyLastLyricLineTool().describeAction(ctx, {
          'scope': 'current',
        }),
        throwsA(
          isA<AiToolArgError>().having(
            (e) => e.message,
            'message',
            contains('Aucun morceau en cours.'),
          ),
        ),
      );
    });
  });

  group('K62 — pluriel', () {
    test('remove_lyrics : « 1 parole supprimée » au singulier', () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final player = _FakePlayer()..current = _song();
      final container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(player),
          lyricsRepositoryProvider.overrideWithValue(_FakeRepo()),
          tagBackupStoreProvider.overrideWithValue(TagBackupStore(root: dir)),
        ],
      );
      addTearDown(container.dispose);
      final ctx = _ctx(container.read(_refProbe));

      final result = await const RemoveLyricsTool().execute(ctx, {});
      expect(result.ok, isTrue);
      expect(result.message, contains('1 parole supprimée'));
      expect(result.message, isNot(contains('1 paroles supprimées')));
    });
  });

  test('shift_lyrics_timestamps : les mots suivent leur ligne', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    const start = Duration(seconds: 5);
    // Déjà dans le fichier.
    final repo = _FakeRepo();
    await repo.embedLyrics(
      _song().filePath,
      synced: SyncedLyrics([
        const LyricLine(
          timestamp: start,
          text: 'Oh yeah',
          words: [
            LyricWord(start: start, duration: start, text: 'Oh'),
            LyricWord(
              start: Duration(milliseconds: 5400),
              duration: start,
              text: 'yeah',
            ),
          ],
        ),
      ]),
    );
    final container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(
          _FakePlayer()..current = _song(),
        ),
        lyricsRepositoryProvider.overrideWithValue(repo),
        tagBackupStoreProvider.overrideWithValue(TagBackupStore(root: dir)),
      ],
    );
    addTearDown(container.dispose);

    final result = await const ShiftLyricsTimestampsTool().execute(
      _ctx(container.read(_refProbe)),
      {'milliseconds': 250},
    );
    expect(result.ok, isTrue, reason: result.message);
    final line = repo.writtenSynced!.lines.single;
    expect(line.timestamp!.inMilliseconds, 5250);
    expect(line.words.map((word) => word.start.inMilliseconds), [5250, 5650]);
  });

  group('K63 — describeAction bornée', () {
    test('adjust_lyrics_offset montre la valeur bornée ±1000 ms', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final ctx = _ctx(container.read(_refProbe));
      const tool = AdjustLyricsOffsetTool();
      expect(
        await tool.describeAction(ctx, {'milliseconds': 5000}),
        contains('+1000 ms'),
      );
      expect(
        await tool.describeAction(ctx, {'milliseconds': -5000}),
        contains('-1000 ms'),
      );
      expect(
        await tool.describeAction(ctx, {'milliseconds': 250}),
        contains('+250 ms'),
      );
    });
  });
}
