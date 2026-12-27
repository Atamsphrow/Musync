/// Savoir tout de suite si l'on est hors ligne, et ne pas le croire à tort.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/platform/internet.dart';

class _Check extends InternetCheck {
  bool? hint;
  bool isThere = false;

  /// How many times a server was asked for.
  int lookups = 0;

  @override
  bool? atOnce() => hint;

  @override
  Future<bool> forSure() async {
    lookups++;
    await Future<void>.delayed(const Duration(seconds: 1));
    return isThere;
  }
}

void main() {
  late _Check check;
  late ProviderContainer container;
  late ProviderSubscription<bool> watched;

  setUp(() => check = _Check());

  /// Somebody wants to know from now on.
  void watch() {
    container = ProviderContainer(
      overrides: [internetCheckProvider.overrideWithValue(check)],
    );
    watched = container.listen(isOfflineProvider, (_, _) {});
  }

  /// Nobody does any more: no clock is left running, or the test fails.
  Future<void> leave(WidgetTester tester) async {
    container.dispose();
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('hors ligne se sait tout de suite, et le reste', (tester) async {
    check.hint = false;
    watch();
    expect(watched.read(), isTrue);
    await tester.pump(const Duration(seconds: 31));
    expect(watched.read(), isTrue);

    // The cable is plugged in again.
    check.hint = true;
    await tester.pump(const Duration(seconds: 5));
    expect(watched.read(), isFalse);
    check.hint = false;
    await tester.pump(const Duration(seconds: 5));
    expect(watched.read(), isTrue);
    await leave(tester);
  });

  testWidgets('en ligne, ou sans le savoir, personne n’est dérangé', (
    tester,
  ) async {
    for (final hint in [true, null]) {
      check.hint = hint;
      watch();
      expect(watched.read(), isFalse);
      await tester.pump(const Duration(seconds: 31));
      expect(watched.read(), isFalse);
      await leave(tester);
    }
    expect(check.lookups, 0);
  });

  testWidgets('Windows peut se tromper : un serveur trouvé a raison', (
    tester,
  ) async {
    check
      ..hint = false
      ..isThere = true;
    watch();
    expect(watched.read(), isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(watched.read(), isFalse);
    await tester.pump(const Duration(seconds: 31));
    expect(watched.read(), isFalse);
    expect(check.lookups, 1);
    await leave(tester);
  });

  test('ce que Windows en dit', () {
    expect(
      [for (var level = 0; level < 6; level++) hasInternetAt(level)],
      [null, false, false, true, false, null],
    );
  });
}
