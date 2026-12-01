// La notification disparaît après 5 min de pause sans usage.
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/player/data/idle_stop_timer.dart';

void main() {
  const timeout = Duration(minutes: 5);

  testWidgets('pause de 5 min : arrêt, une seule fois', (tester) async {
    var stops = 0;
    final timer = IdleStopTimer(timeout: timeout, onExpire: () async => stops++);
    timer.update(playing: false, active: true);
    await tester.pump(const Duration(minutes: 4, seconds: 59));
    expect(stops, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(stops, 1);
    await tester.pump(const Duration(minutes: 10));
    expect(stops, 1);
  });

  testWidgets('reprise avant la fin : rien', (tester) async {
    var stops = 0;
    final timer = IdleStopTimer(timeout: timeout, onExpire: () async => stops++);
    timer.update(playing: false, active: true);
    await tester.pump(const Duration(minutes: 3));
    timer.update(playing: true, active: true);
    await tester.pump(const Duration(minutes: 10));
    expect(stops, 0);
  });

  testWidgets('un seek ou un saut relance l\'attente', (tester) async {
    var stops = 0;
    final timer = IdleStopTimer(timeout: timeout, onExpire: () async => stops++);
    timer.update(playing: false, active: true);
    await tester.pump(const Duration(minutes: 4));
    timer.touch();
    await tester.pump(const Duration(minutes: 4));
    expect(stops, 0);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(stops, 1);
  });

  testWidgets('lecteur déjà arrêté : pas d\'attente', (tester) async {
    var stops = 0;
    final timer = IdleStopTimer(timeout: timeout, onExpire: () async => stops++);
    timer.update(playing: false, active: false);
    timer.touch();
    await tester.pump(const Duration(minutes: 10));
    expect(stops, 0);
    expect(timer.isRunning, isFalse);
  });
}
