// La version PC ne montre rien de ce qui n'existe que sur Android : ni
// réglages, ni gestes du doigt, ni aide sur le téléphone.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/write_failure.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/features/ai_assistant/data/ai_tool.dart';
import 'package:musync/features/ai_assistant/data/app_knowledge.dart';
import 'package:musync/features/ai_assistant/data/assistant_bridge.dart';
import 'package:musync/features/ai_assistant/data/tools/settings_tools.dart';
import 'package:musync/features/desktop/providers/floating_lyrics_provider.dart';
import 'package:musync/features/settings/ui/appearance_tab.dart';
import 'package:musync/features/settings/ui/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Words that only make sense on the phone.
final RegExp _phone = RegExp(
  'bulle|appui long|un tap|téléphone|android|tire la liste|écouteurs',
  caseSensitive: false,
);

final _refProbe = Provider<Ref>((ref) => ref);

AiToolContext _context(ProviderContainer container) => AiToolContext(
  ref: container.read(_refProbe),
  runTool: (_, _) async => AiToolResult.fail('non'),
  hasTool: (_) => false,
  requiresConfirmation: (_) => false,
);

class _FloatingLyrics extends FloatingLyricsNotifier {
  _FloatingLyrics({this.opens = true});

  final bool opens;

  @override
  bool build() => false;

  @override
  Future<void> toggle() async => state = !state && opens;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugIsDesktopOverride = true;
  });
  tearDown(() => debugIsDesktopOverride = null);

  /// Not `pumpAndSettle`: the sources, still loading, turn a wheel for ever.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view
      ..physicalSize = const Size(1280, 2400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(child: MaterialApp(home: child)));
    await settle(tester);
  }

  group('Paramètres', () {
    testWidgets('le Journal a son onglet, sans la carte d’Android', (
      tester,
    ) async {
      await pump(tester, const SettingsScreen());
      await tester.tap(find.text('Journal'));
      await settle(tester);
      expect(find.text('Copier'), findsOneWidget);
      expect(find.text('Notification de lecture'), findsNothing);
      expect(find.text('Paramètres Android'), findsNothing);
      expect(find.textContaining('téléphone'), findsNothing);
    });

    testWidgets('Apparence parle des paroles flottantes', (tester) async {
      await pump(tester, const Scaffold(body: AppearanceTab()));
      expect(find.text('Paroles flottantes'), findsOneWidget);
      expect(find.textContaining('ulle flottante'), findsNothing);
    });

    testWidgets('sur le téléphone, rien ne change', (tester) async {
      debugIsDesktopOverride = false;
      await pump(tester, const SettingsScreen());
      expect(find.text('Journal'), findsNothing);
      await tester.longPress(find.text('Paramètres'));
      await settle(tester);
      expect(find.text('Journal'), findsOneWidget);
    });
  });

  group('écriture refusée', () {
    String describe(int code, {required bool onWindows}) =>
        describeWriteFailure(
          FileSystemException('raté', 'x', OSError('brut', code)),
          onWindows: onWindows,
        );

    test('Windows : la cause, sans parler d’Android', () {
      final said = {
        5: 'lecture seule',
        19: 'lecture seule',
        32: 'autre application',
        33: 'autre application',
        112: 'Espace insuffisant',
        3: 'disparu',
        999: 'brut',
      };
      for (final MapEntry(key: code, value: words) in said.entries) {
        expect(describe(code, onWindows: true), contains(words));
        expect(describe(code, onWindows: true), isNot(contains(_phone)));
      }
    });

    test('téléphone : les mêmes mots qu’avant', () {
      expect(describe(13, onWindows: false), contains('refusée par Android'));
      expect(describe(28, onWindows: false), contains('Espace insuffisant'));
      expect(describe(16, onWindows: false), contains('autre application'));
      // Not « access denied », which is what 5 means on Windows.
      expect(describe(5, onWindows: false), contains('brut'));
    });
  });

  group('assistant', () {
    test('aucune fiche d’aide ne parle du téléphone', () {
      for (final article in appKnowledge) {
        expect(article.textHere, isNot(contains(_phone)));
      }
      final floating = findHelpArticle('comment activer la bulle ?');
      expect(floating?.textHere, contains('touche F'));
    });

    test('il sait qu’il est sur un PC', () {
      final prompt = AssistantBridge.systemPrompt('');
      expect(prompt, contains('sur le PC de l’utilisateur'));
      expect(prompt, isNot(contains('heure du téléphone')));
      expect(prompt, contains('schedule_daily'));
    });

    test('« active la bulle » ouvre les paroles flottantes', () async {
      final container = ProviderContainer(
        overrides: [floatingLyricsProvider.overrideWith(_FloatingLyrics.new)],
      );
      addTearDown(container.dispose);
      final context = _context(container);
      final opened = await const ToggleBubbleTool().execute(context, const {});
      expect(opened.ok, isTrue);
      expect(opened.message, contains('affichées'));
      final closed = await const ToggleBubbleTool().execute(context, const {});
      expect(closed.ok, isTrue);
      expect(closed.message, contains('fermées'));
    });

    test('elles ne s’ouvrent pas : il le dit', () async {
      final container = ProviderContainer(
        overrides: [
          floatingLyricsProvider.overrideWith(
            () => _FloatingLyrics(opens: false),
          ),
        ],
      );
      addTearDown(container.dispose);
      final result = await const ToggleBubbleTool().execute(
        _context(container),
        const {},
      );
      expect(result.ok, isFalse);
    });

    test('« ferme l’app » quitte Musync', () async {
      const channel = MethodChannel('musync/window');
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            ..setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              return null;
            });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final container = ProviderContainer(
        overrides: [
          desktopWindowProvider.overrideWithValue(
            DesktopWindow(isAvailable: true),
          ),
        ],
      );
      addTearDown(container.dispose);
      final result = await const CloseAppTool().execute(
        _context(container),
        const {},
      );
      expect(result.ok, isTrue);
      expect(calls, ['quit']);
    });
  });
}
