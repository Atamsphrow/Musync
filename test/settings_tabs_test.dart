// Paramètres : l'onglet « Lecture » porte les réglages de lecture, et le
// Journal caché s'ouvre toujours sur le bon onglet.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/settings/ui/playback_tab.dart';
import 'package:musync/features/settings/ui/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('Lecture et Journal', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: SettingsScreen())),
    );
    await settle(tester);
    await tester.tap(find.text('Lecture'));
    await settle(tester);
    expect(find.byType(PlaybackTab), findsOneWidget);
    expect(find.text('Fondu entre morceaux'), findsOneWidget);
    expect(find.text('Paroles partout'), findsOneWidget);

    await tester.longPress(find.text('Paramètres'));
    await settle(tester);
    final bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller!.index, 6);
    expect((bar.tabs.last as Tab).text, 'Journal');
    expect(bar.controller!.length, bar.tabs.length);
  });
}
