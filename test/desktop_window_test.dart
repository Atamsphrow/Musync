// Ce que Musync demande à Windows : touches et volet multimédias, plein
// écran, paroles flottantes. Le côté Windows est remplacé par un faux canal.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/features/desktop/floating/floating_lyrics_content.dart';
import 'package:musync/features/desktop/floating/floating_lyrics_window.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/desktop/providers/opened_files_provider.dart';
import 'package:musync/features/desktop/providers/tray_provider.dart';
import 'package:musync/features/desktop/ui/karaoke_view.dart';
import 'package:musync/features/desktop/ui/now_playing_view.dart';
import 'package:musync/features/desktop/ui/player_bar.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/player/ui/widgets/synced_lyrics_view.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';

const _channel = MethodChannel('musync/window');

/// The Windows side: records what is asked, and speaks up on demand.
class _Windows {
  _Windows(
    this.tester, {
    this.media = true,
    this.lyrics = true,
    this.files = const [],
  }) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      return switch (call.method) {
        'startMedia' => media,
        'openLyrics' => lyrics,
        'takeFiles' => files,
        _ => null,
      };
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      ),
    );
  }

  final WidgetTester tester;
  final bool media;
  final bool lyrics;
  final List<String> files;
  final calls = <MethodCall>[];

  List<Object?> argumentsOf(String method) => [
    for (final call in calls)
      if (call.method == method) call.arguments,
  ];

  Future<void> say(String method, Object? value) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, value)),
      (_) {},
    );
    await settle(tester);
  }
}

class _Covers extends MusicScanner {
  @override
  Future<Uint8List?> getArtwork(int songId) async =>
      Uint8List.fromList([songId]);
}

void main() {
  setUp(() => debugIsDesktopOverride = true);
  tearDown(() => debugIsDesktopOverride = null);

  Future<FakePlayer> pumpWindows(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
  }) => pumpDesktop(
    tester,
    prefs: prefs,
    overrides: [
      musicScannerProvider.overrideWithValue(_Covers()),
      fileReaderProvider.overrideWithValue(
        (paths) async => [
          for (final path in paths)
            if (path.endsWith('.mp3'))
              Song(
                id: path.hashCode,
                title: path,
                artist: 'Ailleurs',
                album: '',
                duration: 1000,
                filePath: path,
              ),
        ],
      ),
      desktopWindowProvider.overrideWith((ref) {
        final window = DesktopWindow(isAvailable: true);
        ref.onDispose(window.dispose);
        return window;
      }),
    ],
  );

  Future<void> finish(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 6));

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    List<LogicalKeyboardKey> holding = const [],
  }) async {
    for (final held in holding) {
      await tester.sendKeyDownEvent(held);
    }
    await tester.sendKeyEvent(key);
    for (final held in holding.reversed) {
      await tester.sendKeyUpEvent(held);
    }
    await settle(tester);
  }

  group('volet et touches multimédias', () {
    testWidgets('le morceau et l’état de lecture sont annoncés', (
      tester,
    ) async {
      final windows = _Windows(tester);
      await pumpWindows(tester);
      expect(windows.argumentsOf('mediaTrack'), [
        ['Été indien', 'Joe Dassin'],
      ]);
      expect(windows.argumentsOf('mediaPlaying').last, [true]);
      expect(windows.argumentsOf('mediaCover'), [
        [
          Uint8List.fromList([1]),
        ],
      ]);
      await finish(tester);
    });

    testWidgets('chaque touche commande le lecteur, une seule fois', (
      tester,
    ) async {
      final windows = _Windows(tester);
      final player = await pumpWindows(tester);
      player.calls.clear();
      for (final button in ['pause', 'play', 'next', 'previous', 'inconnu']) {
        await windows.say('mediaButton', button);
      }
      expect(player.calls, ['pause', 'play', 'next', 'previous']);

      // La même touche arrive aussi à la fenêtre quand elle est devant.
      player.calls.clear();
      await press(tester, LogicalKeyboardKey.mediaTrackNext);
      expect(player.calls, isEmpty);
      await finish(tester);
    });

    testWidgets('sans volet, la fenêtre garde ses propres touches', (
      tester,
    ) async {
      _Windows(tester, media: false);
      final player = await pumpWindows(tester);
      player.calls.clear();
      await press(tester, LogicalKeyboardKey.mediaTrackNext);
      expect(player.calls, ['next']);
      await finish(tester);
    });
  });

  group('en plein écran', () {
    double karaokeSize(WidgetTester tester) => tester
        .widget<SyncedLyricsView>(
          find.descendant(
            of: find.byType(KaraokeView),
            matching: find.byType(SyncedLyricsView),
          ),
        )
        .fontSize!;

    testWidgets('F11 ouvre et ferme, Échap ferme', (tester) async {
      final windows = _Windows(tester);
      await pumpWindows(tester);
      await press(tester, LogicalKeyboardKey.f11);
      expect(find.byType(KaraokeView), findsOneWidget);
      expect(
        karaokeSize(tester),
        greaterThan(largeLyricsSize(1280)),
        reason: 'plus grand que la grande vue',
      );
      await press(tester, LogicalKeyboardKey.f11);
      expect(find.byType(KaraokeView), findsNothing);

      await press(tester, LogicalKeyboardKey.f11);
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(KaraokeView), findsNothing);
      expect(windows.argumentsOf('setFullScreen'), [
        [true],
        [false],
        [true],
        [false],
      ]);
      await finish(tester);
    });

    testWidgets('depuis la grande vue, Échap y revient', (tester) async {
      _Windows(tester);
      await pumpWindows(tester);
      await tester.tap(find.byTooltip('Agrandir les paroles'));
      await settle(tester);
      await tester.tap(find.byTooltip('Sing en plein écran (F11)'));
      await settle(tester);
      expect(find.byType(KaraokeView), findsOneWidget);
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(KaraokeView), findsNothing);
      expect(find.byType(NowPlayingView), findsOneWidget);
      await finish(tester);
    });

    testWidgets('l’info-bulle du bouton cliqué ne reste pas par-dessus', (
      tester,
    ) async {
      _Windows(tester);
      await pumpWindows(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      for (final button in [
        'Agrandir les paroles',
        'Sing en plein écran (F11)',
      ]) {
        final place = tester.getCenter(find.byTooltip(button));
        await mouse.moveTo(place);
        await settle(tester);
        expect(find.text(button), findsOneWidget, reason: 'la souris y est');
        await mouse.down(place);
        await mouse.up();
        await mouse.moveTo(const Offset(640, 360));
        await settle(tester);
        expect(find.text(button), findsNothing);
      }
      expect(find.byType(KaraokeView), findsOneWidget);
      await finish(tester);
    });

    testWidgets('les commandes et la souris s’effacent, puis reviennent', (
      tester,
    ) async {
      _Windows(tester);
      final player = await pumpWindows(tester);
      await press(tester, LogicalKeyboardKey.f11);
      double opacity() => tester
          .widgetList<AnimatedOpacity>(
            find.descendant(
              of: find.byType(KaraokeView),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .map((o) => o.opacity)
          .reduce((a, b) => a > b ? a : b);
      final hidden = find.byWidgetPredicate(
        (w) => w is MouseRegion && w.cursor == SystemMouseCursors.none,
      );
      final exit = find.byTooltip('Quitter le plein écran (Échap)');
      bool exitWorks() => exit.hitTestable().evaluate().isNotEmpty;

      // Ouvert au clavier : rien à faire disparaître bien longtemps.
      expect(exitWorks(), isFalse);
      expect(hidden, findsOneWidget);

      // Les touches seules marchent quand même.
      player.calls.clear();
      await press(tester, LogicalKeyboardKey.space);
      expect(player.calls, ['pause']);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(600, 300));
      await mouse.moveTo(const Offset(640, 360));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(exitWorks(), isTrue);
      expect(hidden, findsNothing);
      expect(opacity(), 1);

      // Dès qu'elle s'arrête, plus rien.
      await tester.pump(KaraokeView.idleAfter);
      await tester.pump(const Duration(milliseconds: 200));
      expect(exitWorks(), isFalse);

      // Posée sur les commandes, elle les retient le temps de cliquer.
      await mouse.moveTo(const Offset(600, 300));
      await tester.pump();
      await mouse.moveTo(tester.getCenter(exit));
      await tester.pump(KaraokeView.idleAfter * 2);
      expect(exitWorks(), isTrue);
      await tester.pump(KaraokeView.idleOnControlsAfter);
      await tester.pump(const Duration(milliseconds: 200));
      expect(exitWorks(), isFalse);

      // Enfoncée, sur la barre de progression surtout, elle les garde.
      await mouse.moveTo(const Offset(20, 380));
      await tester.pump();
      await mouse.down(const Offset(20, 380));
      await tester.pump(KaraokeView.idleOnControlsAfter * 2);
      expect(exitWorks(), isTrue);
      await mouse.up();
      await tester.pump(KaraokeView.idleOnControlsAfter);
      await tester.pump(const Duration(milliseconds: 200));
      expect(exitWorks(), isFalse);
      await finish(tester);
    });
  });

  group('paroles flottantes', () {
    testWidgets('Ctrl+Maj+L ouvre, envoie la ligne, puis ferme', (
      tester,
    ) async {
      final windows = _Windows(tester);
      await pumpWindows(tester);
      const chord = [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
      ];
      await press(tester, LogicalKeyboardKey.keyL, holding: chord);

      expect(windows.argumentsOf('openLyrics'), [<int>[]]);
      final sent = FloatingLyricsContent.fromMap(
        windows.argumentsOf('lyrics').last! as Map,
      );
      expect(sent.title, 'Été indien');
      expect(sent.line, demoLines[4]);
      expect(sent.next, demoLines[5]);
      expect(sent.playing, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(FloatingLyricsNotifier.shownKey), isTrue);

      // Démarrée après le premier envoi, elle le redemande.
      final before = windows.argumentsOf('lyrics').length;
      await windows.say('lyricsEvent', 'ready');
      expect(windows.argumentsOf('lyrics'), hasLength(before + 1));

      await press(tester, LogicalKeyboardKey.keyL, holding: chord);
      expect(windows.argumentsOf('closeLyrics'), hasLength(1));
      expect(prefs.getBool(FloatingLyricsNotifier.shownKey), isFalse);
      await finish(tester);
    });

    testWidgets('ses boutons commandent Musync, sa croix la ferme', (
      tester,
    ) async {
      final windows = _Windows(tester);
      final player = await pumpWindows(tester);
      await tester.tap(find.byTooltip('Paroles flottantes (F)'));
      await settle(tester);
      player.calls.clear();
      for (final event in ['playPause', 'next', 'previous']) {
        await windows.say('lyricsEvent', event);
      }
      expect(player.calls, ['pause', 'next', 'previous']);
      await windows.say('lyricsEvent', 'close');
      expect(windows.argumentsOf('closeLyrics'), hasLength(1));
      expect(find.byTooltip('Paroles flottantes (F)'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('laissée ouverte, elle revient à sa place au lancement', (
      tester,
    ) async {
      final windows = _Windows(tester);
      await pumpWindows(
        tester,
        prefs: {
          FloatingLyricsNotifier.shownKey: true,
          FloatingLyricsNotifier.frameKey: ['10', '20', '650', '160'],
        },
      );
      expect(windows.argumentsOf('openLyrics'), [
        [10, 20, 650, 160],
      ]);
      await windows.say('lyricsFrame', [-300, 5, 340, 145]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(FloatingLyricsNotifier.frameKey), [
        '-300',
        '5',
        '340',
        '145',
      ]);
      await finish(tester);
    });

    testWidgets('refusée par Windows, elle le dit et reste fermée', (
      tester,
    ) async {
      _Windows(tester, lyrics: false);
      await pumpWindows(tester);
      await tester.tap(find.byTooltip('Paroles flottantes (F)'));
      await settle(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(FloatingLyricsNotifier.shownKey), isFalse);
      await finish(tester);
    });

    testWidgets('hors de Windows, rien ne la propose', (tester) async {
      // Said rather than guessed: these tests also run on Windows.
      await pumpDesktop(
        tester,
        overrides: [
          desktopWindowProvider.overrideWithValue(
            DesktopWindow(isAvailable: false),
          ),
        ],
      );
      expect(find.byTooltip('Paroles flottantes (F)'), findsNothing);
      await press(tester, LogicalKeyboardKey.keyF);
      expect(find.byType(SnackBar), findsNothing);
      await finish(tester);
    });
  });

  group('près de l’horloge', () {
    testWidgets('l’icône suit la lecture, son menu commande', (tester) async {
      final windows = _Windows(tester);
      final player = await pumpWindows(tester);
      expect(windows.argumentsOf('tray').last, [
        true,
        'Été indien – Joe Dassin',
        true,
        false,
      ]);
      player.calls.clear();
      await windows.say('trayAction', 'playPause');
      await windows.say('trayAction', 'next');
      expect(player.calls, ['pause', 'next']);
      await windows.say('trayAction', 'lyrics');
      expect(windows.argumentsOf('openLyrics'), hasLength(1));
      expect((windows.argumentsOf('tray').last! as List).last, isTrue);
      await finish(tester);
    });

    // L'icône lisait l'état des paroles flottantes pendant qu'elles se
    // mettaient à jour : l'écran entier cédait la place à une erreur.
    testWidgets('morceaux et pauses s’enchaînent, paroles flottantes ouvertes', (
      tester,
    ) async {
      final windows = _Windows(tester);
      final player = await pumpWindows(tester);
      await press(
        tester,
        LogicalKeyboardKey.keyL,
        holding: [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft],
      );
      await settle(tester);
      for (var i = 0; i < 12; i++) {
        final song = player.songs[i % player.songs.length];
        // Les paroles flottantes ont déjà du nouveau quand la lecture change.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(Scaffold).first),
        );
        final appearance = container.read(lyricsAppearanceProvider);
        unawaited(
          container
              .read(lyricsAppearanceProvider.notifier)
              .update(appearance.copyWith(italic: !appearance.italic)),
        );
        player.change(song, playing: i.isOdd);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: 'changement $i');
        final [_, tooltip, playing, lyrics] =
            windows.argumentsOf('tray').last! as List;
        expect(tooltip, startsWith(song.title));
        expect(playing, i.isOdd);
        expect(lyrics, isTrue);
      }
      await finish(tester);
    });

    testWidgets('fermée en plein écran, la fenêtre en sort', (tester) async {
      final windows = _Windows(tester);
      await pumpWindows(tester);
      await press(tester, LogicalKeyboardKey.f11);
      await windows.say('hidden', null);
      expect(find.byType(KaraokeView), findsNothing);
      await finish(tester);
    });

    testWidgets('désactivée dans les Paramètres, l’icône s’en va', (
      tester,
    ) async {
      final windows = _Windows(tester);
      await pumpWindows(tester, prefs: {CloseToTrayNotifier.prefsKey: false});
      expect([
        for (final call in windows.argumentsOf('tray')) (call! as List).first,
      ], everyElement(isFalse));
      await tester.tap(find.byTooltip('Plus d’actions').last);
      await settle(tester);
      expect(find.text('Quitter Musync'), findsNothing);
      await finish(tester);
    });

    testWidgets('« Quitter Musync » quitte pour de bon', (tester) async {
      final windows = _Windows(tester);
      await pumpWindows(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(DesktopPlayerBar),
          matching: find.byTooltip('Plus d’actions'),
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Quitter Musync'));
      await settle(tester);
      expect(windows.argumentsOf('quit'), hasLength(1));
      await finish(tester);
    });
  });

  group('fichiers ouverts depuis l’Explorateur', () {
    testWidgets('celui du lancement joue', (tester) async {
      _Windows(tester, files: [r'D:\ailleurs.mp3']);
      final player = await pumpWindows(tester);
      expect(player.calls, ['playSong ${r'D:\ailleurs.mp3'.hashCode}']);
      await finish(tester);
    });

    testWidgets('plusieurs font une seule file, la bibliothèque reconnue', (
      tester,
    ) async {
      final windows = _Windows(tester);
      final player = await pumpWindows(tester);
      player.calls.clear();
      // Un Musync lancé par fichier choisi : ils arrivent l'un après l'autre.
      for (final path in ['/music/3.mp3', '/ailleurs/x.mp3']) {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          _channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('openFiles', [path]),
          ),
          (_) {},
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await settle(tester);
      expect(player.calls, ['playSong 4']);
      expect(player.lastQueue?.map((s) => s.filePath), [
        '/music/3.mp3',
        '/ailleurs/x.mp3',
      ]);
      expect(windows.calls, isNotEmpty);
      await finish(tester);
    });

    testWidgets('rien de lisible : la lecture en cours continue', (
      tester,
    ) async {
      final windows = _Windows(tester);
      final player = await pumpWindows(tester);
      player.calls.clear();
      await windows.say('openFiles', ['/photo.jpg']);
      expect(player.calls, isEmpty);
      await finish(tester);
    });

    testWidgets('tenus au-dessus de la fenêtre, elle les attend', (
      tester,
    ) async {
      final windows = _Windows(tester);
      await pumpWindows(tester);
      await windows.say('filesHover', true);
      expect(find.text('Déposez pour écouter'), findsOneWidget);
      await windows.say('filesHover', false);
      expect(find.text('Déposez pour écouter'), findsNothing);
      await finish(tester);
    });
  });

  group('sungLength', () {
    LyricLine line(String text, List<String> words) => LyricLine(
      text: text,
      timestamp: Duration.zero,
      words: [
        for (final word in words)
          LyricWord(
            start: Duration.zero,
            duration: const Duration(milliseconds: 100),
            text: word,
          ),
      ],
    );

    test('compte les caractères chantés', () {
      final la = line('la la  mer', ['la', 'la', 'mer']);
      expect(sungLength(la, null), 0);
      expect(sungLength(la, 0), 2);
      expect(sungLength(la, 1), 5);
      expect(sungLength(la, 2), 10);
    });

    test('sans mots, ou avec d’autres mots, la ligne s’allume entière', () {
      expect(sungLength(line('la mer', const []), null), isNull);
      expect(sungLength(line('la mer', ['le', 'ciel']), 0), isNull);
    });
  });

  group('la petite fenêtre', () {
    late List<String> told;

    Future<void> pump(
      WidgetTester tester,
      FloatingLyricsContent content, {
      Size size = const Size(640, 136),
    }) async {
      told = [];
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(floatingLyricsChannel, (call) async {
          told.add(call.method);
          return null;
        });
      addTearDown(
        () => messenger.setMockMethodCallHandler(floatingLyricsChannel, null),
      );
      await tester.pumpWidget(const FloatingLyricsApp());
      unawaited(
        messenger.handlePlatformMessage(
          floatingLyricsChannel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('content', content.toMap()),
          ),
          (_) {},
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('prévient qu’elle est prête et ne prend jamais le focus', (
      tester,
    ) async {
      await pump(
        tester,
        const FloatingLyricsContent(line: 'Une ligne', next: 'La suivante'),
      );
      expect(told, ['ready']);
      expect(find.text('Une ligne', findRichText: true), findsOneWidget);
      expect(find.text('La suivante'), findsOneWidget);
      await tester.tapAt(const Offset(300, 60));
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.context, isNull);
    });

    testWidgets('les boutons n’existent qu’au survol', (tester) async {
      await pump(tester, const FloatingLyricsContent(line: 'Une ligne'));
      await tester.tapAt(tester.getCenter(find.byIcon(Icons.skip_next)));
      expect(told, isNot(contains('next')));
      told.clear();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(-10, -10));
      await mouse.moveTo(const Offset(300, 60));
      await tester.pumpAndSettle();
      for (final icon in [
        Icons.skip_previous,
        Icons.play_arrow,
        Icons.skip_next,
        Icons.close,
      ]) {
        await tester.tap(find.byIcon(icon));
      }
      expect(told, ['previous', 'playPause', 'next', 'close']);

      // Rouverte plus tard, elle ne les montre pas d'elle-même.
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.byIcon(Icons.skip_next)));
      expect(told.last, isNot('next'));
    });

    testWidgets('se déplace, et s’étire par son coin', (tester) async {
      await pump(tester, const FloatingLyricsContent(line: 'Une ligne'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(300, 60));
      await tester.pumpAndSettle();
      Future<List<String>> drag(Offset from) async {
        told.clear();
        await mouse.moveTo(from);
        await tester.pumpAndSettle();
        await mouse.down(from);
        await mouse.moveBy(const Offset(30, 10));
        await mouse.moveBy(const Offset(30, 10));
        await mouse.up();
        await tester.pump();
        return told.toSet().toList();
      }

      expect(await drag(const Offset(300, 50)), [
        'dragStart',
        'move',
        'dragEnd',
      ]);
      expect(await drag(const Offset(630, 126)), [
        'dragStart',
        'resize',
        'dragEnd',
      ]);
    });

    testWidgets('une longue ligne rapetisse au lieu de déborder', (
      tester,
    ) async {
      final text = 'Une saison qui n’existe que dans le Nord ' * 3;
      for (final size in const [
        Size(320, 96),
        Size(640, 136),
        Size(1600, 300),
      ]) {
        await pump(
          tester,
          FloatingLyricsContent(line: text, sung: 12, fontScale: 1.4),
          size: size,
        );
        expect(tester.takeException(), isNull, reason: '$size');
        await tester.pumpWidget(const SizedBox());
      }
    });

    test('un contenu abîmé garde les valeurs par défaut', () {
      final content = FloatingLyricsContent.fromMap(const {
        'title': 3,
        'line': 'ok',
      });
      expect(content, const FloatingLyricsContent(line: 'ok'));
    });
  });
}
