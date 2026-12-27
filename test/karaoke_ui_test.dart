/// PC : les écrans du karaoké — le bouton, la première fois, le bandeau sous
/// les paroles, les réglages et les messages.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/platform/internet.dart';
import 'package:musync/features/desktop/ui/karaoke_view.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/providers/graphics_card.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/karaoke/ui/karaoke_setup.dart';
import 'package:musync/features/karaoke/ui/lyrics_strip.dart';
import 'package:musync/features/karaoke/ui/voice_button.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:path/path.dart' as p;

import 'desktop_shell_harness.dart';

/// Shows what the test wants, and writes down what is asked of it.
class _Karaoke extends KaraokeNotifier {
  _Karaoke(this._first);

  final KaraokeState _first;
  final List<String> calls = [];

  @override
  KaraokeState build() => _first;

  void show(KaraokeState next) => state = next;

  @override
  void toggle() {
    calls.add('toggle');
    state = KaraokeState(isOn: !state.isOn);
  }

  @override
  void retry() => calls.add('retry');
  @override
  void writeLyrics(Song song, {String? language}) =>
      calls.add('écrire ${song.id} $language');
  @override
  void cancelLyrics(Song song) => calls.add('annuler ${song.id}');
  @override
  Future<void> removeLyrics(Song song) async =>
      calls.add('supprimer ${song.id}');
  @override
  Future<void> clearInstrumentals() async => calls.add('vider');
}

class _NoInternet extends InternetCheck {
  const _NoInternet();

  @override
  bool? atOnce() => false;

  @override
  Future<bool> forSure() async => false;
}

class _Models extends KaraokeModelsNotifier {
  _Models(this._first);

  final Map<KaraokeModel, ModelStatus> _first;
  final List<String> calls = [];

  @override
  Future<Map<KaraokeModel, ModelStatus>> build() async => _first;

  void show(KaraokeModel model, ModelStatus status) =>
      state = AsyncData({...state.requireValue, model: status});

  @override
  Future<void> download(KaraokeModel model) async {
    calls.add('télécharger ${model.name}');
    show(model, const ModelDownloading(0));
  }

  @override
  void cancel(KaraokeModel model) {
    calls.add('arrêter ${model.name}');
    show(model, const ModelMissing());
  }

  @override
  Future<void> delete(KaraokeModel model) async {
    calls.add('supprimer ${model.name}');
    show(model, const ModelMissing());
  }
}

class _Card extends GraphicsCardNotifier {
  _Card(this._first);

  final GraphicsCardState _first;

  @override
  Future<GraphicsCardState> build() async => _first;

  void show(GraphicsCardState next) => state = AsyncData(next);

  @override
  Future<void> want(bool isWanted) async =>
      show(GraphicsCardState(module: 'carte.dll', isWanted: isWanted));
}

Map<KaraokeModel, ModelStatus> _statuses({
  ModelStatus voice = const ModelReady(),
  ModelStatus light = const ModelReady(),
  ModelStatus precise = const ModelMissing(),
}) => {
  KaraokeModel.voice: voice,
  KaraokeModel.lightLyrics: light,
  KaraokeModel.preciseLyrics: precise,
};

final _nothing = _statuses(
  voice: const ModelMissing(),
  light: const ModelMissing(),
);

GeneratedLyrics _generated({bool isKnown = false, bool hadText = false}) =>
    GeneratedLyrics(
      WrittenLyrics(
        const [
          SungLine('Hello my world', [
            SungWord('Hello', 1.5, 2),
            SungWord('my', 2, 2.25),
            SungWord('world', 2.25, 3),
          ]),
          SungLine('Goodbye', [SungWord('Goodbye', 4, 5)]),
        ],
        language: 'en',
        isKnown: isKnown,
      ),
      hadText: hadText,
    );

void main() {
  setUp(() => debugIsDesktopOverride = true);
  tearDown(() => debugIsDesktopOverride = null);

  late _Karaoke karaoke;
  late _Models models;

  Future<void> open(
    WidgetTester tester, {
    KaraokeState state = const KaraokeState(),
    Map<KaraokeModel, ModelStatus>? statuses,
    SyncedLyrics? synced,
    UnsyncedLyrics? unsynced,
    Song? song,
    FakePlayer? player,
    Size size = const Size(1280, 720),
    List<Override> overrides = const [],
  }) async {
    karaoke = _Karaoke(state);
    models = _Models(statuses ?? _statuses());
    final songs = player?.songs ?? demoSongs();
    await pumpDesktop(
      tester,
      size: size,
      player: player ?? FakePlayer(song: songs.first, songs: songs),
      overrides: [
        karaokeProvider.overrideWith(() => karaoke),
        karaokeModelsProvider.overrideWith(() => models),
        currentLyricsProvider.overrideWith(
          (ref) async =>
              (song: song ?? songs.first, synced: synced, unsynced: unsynced),
        ),
        ...overrides,
      ],
    );
  }

  Future<void> press(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await settle(tester);
  }

  Future<void> pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await settle(tester);
  }

  /// Lets the timers of the lyrics view and of the messages run out.
  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
  }

  group('« Karaoké »', () {
    testWidgets('la touche K, le bouton et le menu', (tester) async {
      await open(tester);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      expect(karaoke.calls, ['toggle']);
      await tester.tap(find.byType(VoiceButton));
      await settle(tester);
      expect(karaoke.calls, ['toggle', 'toggle']);

      await tester.tap(find.byTooltip('Plus d’actions'));
      await settle(tester);
      await press(tester, 'Karaoké');
      expect(karaoke.calls, hasLength(3));
      await tester.tap(find.byTooltip('Plus d’actions'));
      await settle(tester);
      expect(find.text('Arrêter le karaoké'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('pas en écrivant un mot', (tester) async {
      await open(tester);
      await tester.tap(find.byType(EditableText).first);
      await settle(tester);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      expect(karaoke.calls, isEmpty);
      await finish(tester);
    });

    testWidgets('le bouton dit où en est la voix', (tester) async {
      await open(tester);
      Future<void> check(KaraokeState state, String text, double? ring) async {
        karaoke.show(state);
        await tester.pump();
        expect(find.byTooltip(text), findsOneWidget);
        final rings = find.descendant(
          of: find.byType(VoiceButton),
          matching: find.byType(CircularProgressIndicator),
        );
        if (ring == null) return expect(rings, findsNothing);
        final shown = tester.widget<CircularProgressIndicator>(rings);
        expect(shown.value ?? -1, ring);
      }

      await check(const KaraokeState(), 'Karaoké (K)', null);
      await check(const KaraokeState(isOn: true), 'La voix va partir', -1);
      await check(
        const KaraokeState(
          isOn: true,
          progress: 0.25,
          wait: Duration(milliseconds: 11200),
        ),
        'La voix part dans 12 s',
        0.25,
      );
      await check(
        const KaraokeState(
          isOn: true,
          progress: 0.1,
          wait: Duration(seconds: 61),
        ),
        'La voix part dans 2 min',
        0.1,
      );
      await check(
        const KaraokeState(isOn: true, isVoiceGone: true, progress: 0.6),
        'Arrêter le karaoké (K)',
        null,
      );
      await check(
        const KaraokeState(isOn: true, failure: 'Ce fichier est illisible.'),
        'Ce fichier est illisible.',
        null,
      );
      models.show(.voice, ModelDownloading(_half(.voice)));
      await check(const KaraokeState(isOn: true), 'Téléchargement : 50 %', 0.5);
      models.show(.voice, ModelDownloading(_half(.voice), isCut: true));
      await check(
        const KaraokeState(isOn: true),
        'Téléchargement : 50 %, connexion coupée',
        0.5,
      );
      await finish(tester);
    });

    testWidgets('sans morceau, elle attend le prochain', (tester) async {
      await open(
        tester,
        state: const KaraokeState(isOn: true),
        player: FakePlayer(),
      );
      expect(
        find.byTooltip(
          'Karaoké activé : les morceaux seront joués sans la voix',
        ),
        findsOneWidget,
      );
      expect(find.byType(LyricsStrip), findsNothing);
      await finish(tester);
    });

    testWidgets('le temps qui reste est écrit, en plein écran aussi', (
      tester,
    ) async {
      await open(
        tester,
        state: const KaraokeState(
          isOn: true,
          progress: 0.1,
          wait: Duration(seconds: 9),
        ),
      );
      expect(find.text('La voix part dans 9 s'), findsOneWidget);
      await pressKey(tester, LogicalKeyboardKey.f11);
      expect(
        find.descendant(
          of: find.byType(KaraokeView),
          matching: find.text('La voix part dans 9 s'),
        ),
        findsOneWidget,
      );
      karaoke.show(const KaraokeState(isOn: true, isVoiceGone: true));
      await settle(tester);
      expect(find.textContaining('La voix part'), findsNothing);
      await finish(tester);
    });
  });

  group('la première fois', () {
    testWidgets('choisir, télécharger, et la voix partira toute seule', (
      tester,
    ) async {
      await open(tester, statuses: _nothing);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      expect(find.text('Karaoké'), findsOneWidget);
      expect(find.text('Télécharger (394 Mo)'), findsOneWidget);
      await press(tester, 'Ne pas les écrire');
      expect(find.text('Télécharger (169 Mo)'), findsOneWidget);
      await press(tester, 'Les écrire avec moins de fautes');
      expect(karaoke.calls, isEmpty);

      await press(tester, 'Télécharger (930 Mo)');
      expect(models.calls, [
        'télécharger ${KaraokeModel.voice.name}',
        'télécharger ${KaraokeModel.preciseLyrics.name}',
      ]);
      expect(karaoke.calls, ['toggle']);
      models.show(.voice, const ModelDownloading(84341611));
      await tester.pump();
      expect(find.text('50 % de 169 Mo'), findsOneWidget);
      expect(find.text('En attente · 762 Mo'), findsOneWidget);

      models.show(.voice, const ModelReady());
      await settle(tester);
      expect(find.text('Installé · 169 Mo'), findsOneWidget);
      models.show(.preciseLyrics, const ModelReady());
      await settle(tester);
      expect(find.byType(KaraokeSetup), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      await finish(tester);
    });

    testWidgets('« Pas maintenant » ne change rien', (tester) async {
      await open(tester, statuses: _nothing);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      await press(tester, 'Pas maintenant');
      expect(find.byType(KaraokeSetup), findsNothing);
      expect(karaoke.calls, isEmpty);
      expect(models.calls, isEmpty);
      await finish(tester);
    });

    testWidgets('« Arrêter » arrête tout', (tester) async {
      await open(tester, statuses: _nothing);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      await press(tester, 'Télécharger (394 Mo)');
      await press(tester, 'Arrêter');
      expect(models.calls.skip(2), [
        'arrêter ${KaraokeModel.voice.name}',
        'arrêter ${KaraokeModel.lightLyrics.name}',
      ]);
      expect(find.byType(KaraokeSetup), findsNothing);
      await finish(tester);
    });

    testWidgets('fenêtre fermée, un message dit la suite', (tester) async {
      await open(tester, statuses: _nothing);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      await press(tester, 'Télécharger (394 Mo)');
      await press(tester, 'Continuer à écouter');
      expect(find.byType(KaraokeSetup), findsNothing);

      models.show(.voice, const ModelReady());
      await settle(tester);
      expect(
        find.text('Le modèle qui sépare la voix est installé.'),
        findsOneWidget,
      );
      models.show(.lightLyrics, const ModelFailed('Connexion coupée.'));
      await settle(tester);
      expect(find.text('Connexion coupée.'), findsOneWidget);
      models.calls.clear();
      await press(tester, 'Réessayer');
      expect(models.calls, ['télécharger ${KaraokeModel.lightLyrics.name}']);
      await finish(tester);
    });

    testWidgets('« Réessayer » ne reprend que ce qui manque', (tester) async {
      await open(tester, statuses: _nothing);
      await pressKey(tester, LogicalKeyboardKey.keyK);
      await press(tester, 'Télécharger (394 Mo)');
      models
        ..show(.voice, const ModelReady())
        ..show(.lightLyrics, const ModelFailed('Connexion coupée.'));
      await settle(tester);
      expect(find.text('Connexion coupée.'), findsOneWidget);
      models.calls.clear();
      await press(tester, 'Réessayer');
      expect(models.calls, ['télécharger ${KaraokeModel.lightLyrics.name}']);
      expect(find.text('Installé · 169 Mo'), findsOneWidget);
      models.show(.lightLyrics, const ModelReady());
      await settle(tester);
      expect(find.byType(KaraokeSetup), findsNothing);
      await finish(tester);
    });

    testWidgets('déjà en route depuis les réglages : plus rien à choisir', (
      tester,
    ) async {
      await open(
        tester,
        statuses: _statuses(
          voice: const ModelDownloading(1000000),
          light: const ModelMissing(),
        ),
      );
      await pressKey(tester, LogicalKeyboardKey.keyK);
      expect(find.text('0 % de 169 Mo'), findsOneWidget);
      expect(find.textContaining('Télécharger ('), findsNothing);
      expect(karaoke.calls, ['toggle']);
      // A second time, it is only looked at.
      await press(tester, 'Continuer à écouter');
      await pressKey(tester, LogicalKeyboardKey.keyK);
      expect(find.text('0 % de 169 Mo'), findsOneWidget);
      expect(karaoke.calls, ['toggle']);
      await press(tester, 'Continuer à écouter');
      await finish(tester);
    });

    testWidgets('pour des paroles, avec le modèle qui manque', (tester) async {
      await open(tester, statuses: _statuses(light: const ModelMissing()));
      await press(tester, 'Écrire');
      expect(find.text('Écrire les paroles à l’écoute'), findsOneWidget);
      expect(find.text('Ne pas les écrire'), findsNothing);
      await press(tester, 'Télécharger (225 Mo)');
      expect(models.calls, ['télécharger ${KaraokeModel.lightLyrics.name}']);
      expect(karaoke.calls, ['écrire 1 null']);
      await press(tester, 'Continuer à écouter');
      await finish(tester);
    });

    testWidgets('dans la langue choisie, pour le morceau d’alors', (
      tester,
    ) async {
      final player = FakePlayer(song: demoSongs().first, songs: demoSongs());
      await open(
        tester,
        player: player,
        statuses: _statuses(light: const ModelMissing()),
        state: const KaraokeState(lyrics: LyricsFailed(.language, 'Pas sûr.')),
      );
      await press(tester, 'Choisir la langue');
      await press(tester, 'Anglais');
      player.change(player.songs[1], playing: true);
      await settle(tester);
      await press(tester, 'Télécharger (225 Mo)');
      expect(karaoke.calls, ['écrire 1 en']);
      await press(tester, 'Continuer à écouter');
      await finish(tester);
    });
  });

  group('le bandeau sous les paroles', () {
    Finder strip(String text) => find.descendant(
      of: find.byType(LyricsStrip),
      matching: find.text(text),
    );

    testWidgets('propose d’écrire ce qui manque', (tester) async {
      await open(tester);
      await tester.tap(strip('Écrire'));
      await settle(tester);
      expect(karaoke.calls, ['écrire 1 null']);
      await finish(tester);
    });

    testWidgets('dit tout de suite que rien ne viendra d’Internet', (
      tester,
    ) async {
      const text = 'Pas d’Internet : Musync écrit les paroles à l’écoute';
      const writing = KaraokeState(lyrics: ListeningAlong(0.1));
      for (final (unsynced, shows) in [
        (null, findsOneWidget),
        // They are there already: they have only to be placed.
        (const UnsyncedLyrics('Un\nDeux'), findsNothing),
      ]) {
        await open(
          tester,
          state: writing,
          unsynced: unsynced,
          overrides: [
            internetCheckProvider.overrideWithValue(const _NoInternet()),
          ],
        );
        expect(strip(text), shows);
        await finish(tester);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('propose de caler un texte simple', (tester) async {
      await open(tester, unsynced: const UnsyncedLyrics('Un\nDeux'));
      await tester.tap(strip('Caler'));
      await settle(tester);
      expect(karaoke.calls, ['écrire 1 null']);
      await finish(tester);
    });

    testWidgets('se tait quand le fichier a ses paroles, ou qu’elles sont '
        'celles d’avant', (tester) async {
      await open(
        tester,
        synced: SyncedLyrics(const [
          LyricLine(text: 'Un', timestamp: Duration(seconds: 1)),
        ]),
      );
      expect(tester.getSize(find.byType(LyricsStrip)), Size.zero);
      await tester.pumpWidget(const SizedBox());
      await open(tester, song: demoSongs()[1]);
      expect(tester.getSize(find.byType(LyricsStrip)), Size.zero);
      await finish(tester);
    });

    testWidgets('dit où en est l’écriture, et l’arrête', (tester) async {
      await open(
        tester,
        state: const KaraokeState(lyrics: SeparatingVoice(0.123)),
      );
      expect(
        strip('Étape 1 sur 2 : la voix est séparée de la musique'),
        findsOneWidget,
      );
      expect(strip('12 %'), findsOneWidget);
      karaoke.show(const KaraokeState(lyrics: ListeningToVoice(0.5)));
      await tester.pump();
      expect(strip('Étape 2 sur 2 : Musync écoute la voix'), findsOneWidget);
      expect(strip('50 %'), findsOneWidget);
      karaoke.show(const KaraokeState(lyrics: ListeningAlong(0.6)));
      await tester.pump();
      expect(find.textContaining('à mesure'), findsOneWidget);
      expect(strip('60 %'), findsOneWidget);
      karaoke.show(const KaraokeState(lyrics: AwaitingModel()));
      models.show(.lightLyrics, ModelDownloading(_half(.lightLyrics)));
      await tester.pump();
      expect(strip('Téléchargement du modèle'), findsOneWidget);
      expect(strip('50 %'), findsOneWidget);
      models.show(
        .lightLyrics,
        ModelDownloading(_half(.lightLyrics), isCut: true),
      );
      await tester.pump();
      expect(find.textContaining('modèle : connexion coupée'), findsOneWidget);
      await tester.tap(find.byTooltip('Arrêter'));
      expect(karaoke.calls, ['annuler 1']);
      await finish(tester);
    });

    testWidgets('dit ce qui a manqué, avec ce qui peut y faire', (
      tester,
    ) async {
      await open(
        tester,
        state: const KaraokeState(lyrics: LyricsFailed(.language, 'Pas sûr.')),
      );
      await tester.tap(strip('Choisir la langue'));
      await settle(tester);
      await press(tester, 'Français');
      await tester.tap(strip('Choisir la langue'));
      await settle(tester);
      await press(tester, 'La reconnaître automatiquement');
      await tester.tap(strip('Choisir la langue'));
      await settle(tester);
      await press(tester, 'Annuler');
      expect(karaoke.calls, ['écrire 1 fr', 'écrire 1 null']);

      karaoke.show(
        const KaraokeState(lyrics: LyricsFailed(.memory, 'Pas la place.')),
      );
      await tester.pump();
      await tester.tap(strip('Réessayer'));
      await settle(tester);
      expect(karaoke.calls.last, 'retry');

      karaoke.show(
        const KaraokeState(lyrics: LyricsFailed(.silence, 'Rien à entendre.')),
      );
      await tester.pump();
      expect(strip('Rien à entendre.'), findsOneWidget);
      expect(strip('Réessayer'), findsNothing);
      await tester.tap(find.byTooltip('Fermer').last);
      expect(karaoke.calls.last, 'annuler 1');
      await finish(tester);
    });

    testWidgets('dit d’où viennent celles de Musync', (tester) async {
      for (final (lyrics, text) in [
        (_generated(), 'Paroles écrites à l’écoute'),
        (_generated(isKnown: true, hadText: true), 'Texte du fichier, calé'),
        (_generated(hadText: true), 'n’est pas ce qui est chanté'),
      ]) {
        await open(tester, synced: lyrics);
        expect(
          find.descendant(
            of: find.byType(LyricsStrip),
            matching: find.textContaining(text),
          ),
          findsOneWidget,
        );
        await finish(tester);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('refaire ou supprimer celles de Musync', (tester) async {
      await open(tester, synced: _generated());
      await tester.tap(find.byTooltip('Que faire de ces paroles'));
      await settle(tester);
      await press(tester, 'Refaire…');
      await press(tester, 'Anglais');
      expect(karaoke.calls, ['écrire 1 en']);
      await tester.tap(find.byTooltip('Que faire de ces paroles'));
      await settle(tester);
      await press(tester, 'Supprimer');
      expect(karaoke.calls.last, 'supprimer 1');
      await finish(tester);
    });

    testWidgets('elles ne se décalent pas ligne par ligne', (tester) async {
      final lyrics = _generated();
      for (final (synced, count) in [
        (lyrics, 0),
        // Those of a file do.
        (SyncedLyrics(lyrics.lines), 1),
      ]) {
        await open(tester, synced: synced);
        await tester.longPress(
          find.descendant(
            of: find.byType(SyncedLyricsView),
            matching: find.textContaining('Goodbye'),
          ),
        );
        await settle(tester);
        expect(find.text('100 ms'), findsExactly(count * 2));
        await finish(tester);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('elles s’enregistrent dans le fichier', (tester) async {
      final folder = Directory.systemTemp.createTempSync('karaoke_ui');
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File(p.join(folder.path, 'a.mp3'))
        ..writeAsBytesSync(List.filled(4096, 7));
      final song = Song(
        id: 1,
        title: 'Titre',
        artist: 'Artiste',
        album: 'Album',
        duration: 240000,
        filePath: file.path,
      );
      final lyrics = _generated();
      await open(
        tester,
        player: FakePlayer(song: song, songs: [song]),
        synced: lyrics,
      );
      await tester.tap(find.byTooltip('Que faire de ces paroles'));
      await settle(tester);
      await tester.tap(find.text('Enregistrer dans le fichier'));
      final message = find.text('Paroles enregistrées dans le fichier.');
      // The disk answers in real time.
      for (var i = 0; i < 200 && message.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(message, findsOneWidget);
      final written = await tester.runAsync(
        () => Id3Reader.readLyricsFrames(file.path),
      );
      expect(
        written?.synced?.lines.map((line) => (line.timestamp, line.text)),
        [
          (const Duration(milliseconds: 1500), 'Hello my world'),
          (const Duration(seconds: 4), 'Goodbye'),
        ],
      );
      await finish(tester);
    });
  });

  group('en plein écran', () {
    double opacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.descendant(
              of: find.byType(KaraokeView),
              matching: find.byType(LyricsStrip),
            ),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;

    testWidgets('sans rien à chanter, l’attente reste en vue', (tester) async {
      await open(
        tester,
        state: const KaraokeState(lyrics: ListeningToVoice(0.5)),
      );
      await pressKey(tester, LogicalKeyboardKey.f11);
      await tester.pump(KaraokeView.idleAfter);
      await settle(tester);
      expect(opacity(tester), 1);
      karaoke.show(const KaraokeState());
      await settle(tester);
      expect(opacity(tester), 0);
      await finish(tester);
    });

    testWidgets('dit quel mode est en cours, sans le changer', (tester) async {
      await open(tester);
      await pressKey(tester, LogicalKeyboardKey.f11);
      Future<void> check(KaraokeState state, String mode) async {
        karaoke.show(state);
        await settle(tester);
        expect(
          find.descendant(
            of: find.byType(KaraokeView),
            matching: find.text(mode),
          ),
          findsOneWidget,
        );
      }

      await check(const KaraokeState(), 'Sing (avec la voix)');
      await check(const KaraokeState(isOn: true, isVoiceGone: true), 'Karaoké');
      // Until the voice is gone, it is still there to sing along with.
      await check(
        const KaraokeState(isOn: true, failure: 'Ce fichier est illisible.'),
        'Sing (avec la voix)',
      );
      expect(karaoke.calls, isEmpty);
      await finish(tester);
    });

    testWidgets('s’appelle comme le mode en cours', (tester) async {
      await open(tester);
      Future<void> check(String name) async {
        await tester.tap(find.byTooltip('Plus d’actions'));
        await settle(tester);
        expect(find.text('$name en plein écran'), findsOneWidget);
        await pressKey(tester, LogicalKeyboardKey.escape);
        await tester.tap(find.byTooltip('Agrandir les paroles'));
        await settle(tester);
        expect(find.byTooltip('$name en plein écran (F11)'), findsOneWidget);
        await pressKey(tester, LogicalKeyboardKey.escape);
      }

      await check('Sing');
      karaoke.show(const KaraokeState(isOn: true, isVoiceGone: true));
      await settle(tester);
      await check('Karaoké');
      expect(karaoke.calls, isEmpty);
      await finish(tester);
    });

    testWidgets('rien ne cache les paroles une fois écrites', (tester) async {
      await open(tester, synced: _generated());
      await pressKey(tester, LogicalKeyboardKey.f11);
      final strip = find.descendant(
        of: find.byType(KaraokeView),
        matching: find.byType(LyricsStrip),
      );
      expect(tester.getSize(strip), Size.zero);
      karaoke.show(const KaraokeState(lyrics: ListeningToVoice(0.5)));
      await tester.pump(KaraokeView.idleAfter);
      await settle(tester);
      expect(opacity(tester), 0);
      await finish(tester);
    });
  });

  group('les réglages', () {
    Future<void> openSettings(WidgetTester tester) async {
      await press(tester, 'Paramètres');
      await press(tester, 'Lecture');
    }

    Finder button(String title, String label) => find.descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
      matching: find.text(label),
    );

    testWidgets('chaque modèle se télécharge, s’arrête et se supprime', (
      tester,
    ) async {
      await open(
        tester,
        statuses: _statuses(light: const ModelFailed('Connexion coupée.')),
      );
      await openSettings(tester);
      final download = button('Paroles, modèle précis', 'Télécharger');
      await tester.ensureVisible(download);
      await settle(tester);
      await tester.tap(download);
      await tester.pump();
      await tester.tap(button('Paroles, modèle précis', 'Arrêter'));
      await tester.pump();
      expect(find.text('Connexion coupée.'), findsOneWidget);
      await tester.tap(button('Paroles, modèle rapide', 'Réessayer'));
      await tester.pump();
      expect(models.calls, [
        'télécharger ${KaraokeModel.preciseLyrics.name}',
        'arrêter ${KaraokeModel.preciseLyrics.name}',
        'télécharger ${KaraokeModel.lightLyrics.name}',
      ]);

      await tester.tap(button('Séparer la voix', 'Supprimer'));
      await settle(tester);
      await press(tester, 'Annuler');
      expect(models.calls, hasLength(3));
      await tester.tap(button('Séparer la voix', 'Supprimer'));
      await settle(tester);
      await tester.tap(find.text('Supprimer').last);
      await settle(tester);
      expect(models.calls.last, 'supprimer ${KaraokeModel.voice.name}');
      await finish(tester);
    });

    testWidgets('la carte graphique : ce qu’elle vaut, et son bouton', (
      tester,
    ) async {
      final card = _Card(const GraphicsCardState(module: 'carte.dll'));
      await open(
        tester,
        overrides: [graphicsCardProvider.overrideWith(() => card)],
      );
      await openSettings(tester);
      CardTrial trial(int took, {bool isRight = true}) => CardTrial(
        card: 'Radeon',
        isRight: isRight,
        took: Duration(milliseconds: took),
        processorTook: const Duration(milliseconds: 2600),
      );
      Future<void> says(String text, {bool isOn = true}) async {
        await tester.pump();
        expect(find.textContaining(text), findsOneWidget);
        final tile = find.widgetWithText(SwitchListTile, 'Carte graphique');
        expect(tester.widget<SwitchListTile>(tile).value, isOn);
      }

      await says('Musync l’essaiera au prochain morceau');
      for (final (trials, isAside, text) in [
        ({KaraokeModel.voice: trial(260)}, false, 'sépare la voix 10 fois'),
        (
          {KaraokeModel.voice: trial(1900)},
          false,
          'Avec Radeon, Musync sépare la voix 1,4 fois plus vite.',
        ),
        (
          {KaraokeModel.voice: trial(2500)},
          false,
          'Radeon ne fait pas gagner de temps : le processeur s’en charge.',
        ),
        (
          {
            KaraokeModel.voice: trial(2600),
            KaraokeModel.lightLyrics: trial(1300),
          },
          false,
          'Avec Radeon, Musync écoute la voix 2 fois plus vite.',
        ),
        (
          {KaraokeModel.voice: trial(260, isRight: false)},
          false,
          'n’a pas réussi l’essai',
        ),
        (
          {KaraokeModel.voice: const CardTrial.none()},
          false,
          'Aucune ne convient',
        ),
        ({KaraokeModel.voice: trial(260)}, true, 's’est arrêtée en route'),
      ]) {
        card.show(
          GraphicsCardState(
            module: 'carte.dll',
            trials: trials,
            isAside: isAside,
          ),
        );
        await says(text);
      }
      await tester.ensureVisible(find.text('Carte graphique'));
      await settle(tester);
      await press(tester, 'Carte graphique');
      await says('Le processeur fait tous les calculs.', isOn: false);
      card.show(const GraphicsCardState());
      await tester.pump();
      expect(find.text('Carte graphique'), findsNothing);
      await finish(tester);
    });

    testWidgets('les instrumentaux : leur place, et « Vider »', (tester) async {
      final folder = Directory.systemTemp.createTempSync('karaoke_ui');
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File(p.join(folder.path, 'a.voice.wav'));
      file.openSync(mode: FileMode.write)
        ..truncateSync(1240000000)
        ..closeSync();
      await open(
        tester,
        overrides: [
          instrumentalCacheProvider.overrideWith(
            (ref) async => InstrumentalCache(folder),
          ),
        ],
      );
      await openSettings(tester);
      expect(find.textContaining('1,2 Go sur 2 Go au plus'), findsOneWidget);
      await tester.ensureVisible(find.text('Vider'));
      await settle(tester);
      await press(tester, 'Vider');
      file.deleteSync();
      await tester.tap(find.text('Supprimer').last);
      await settle(tester);
      expect(karaoke.calls, ['vider']);
      expect(find.text('Aucun pour l’instant'), findsOneWidget);
      expect(find.text('Vider'), findsNothing);
      await finish(tester);
    });
  });

  testWidgets('la voix ne peut pas partir : un message le dit', (tester) async {
    await open(tester, state: const KaraokeState(isOn: true));
    karaoke.show(const KaraokeState(isOn: true, failure: 'Illisible.'));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('Illisible.'),
      ),
      findsOneWidget,
    );
    await press(tester, 'Réessayer');
    expect(karaoke.calls, ['retry']);
    await finish(tester);
  });
}

int _half(KaraokeModel model) => (model.size / 2).ceil();
