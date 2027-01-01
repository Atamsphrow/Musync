// La bulle ne s'ouvre qu'une fois les paroles synchronisées confirmées :
// sinon, au début d'un morceau à paroles simples, elle s'ouvrait le temps
// du chargement puis se refermait (notification éclair).
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/bubble/providers/bubble_provider.dart';

void main() {
  test('ouvrir : seulement avec des paroles synchronisées confirmées', () {
    expect(bubbleMayOpen(shouldShow: true, hasSyncedLyrics: true), isTrue);
    expect(bubbleMayOpen(shouldShow: true, hasSyncedLyrics: null), isFalse);
    expect(bubbleMayOpen(shouldShow: true, hasSyncedLyrics: false), isFalse);
  });

  test('fermer : jamais retenu', () {
    expect(bubbleMayOpen(shouldShow: false, hasSyncedLyrics: null), isTrue);
    expect(bubbleMayOpen(shouldShow: false, hasSyncedLyrics: true), isTrue);
  });
}
