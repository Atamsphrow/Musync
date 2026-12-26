// Pendant le chargement d'une nouvelle file, l'ancien index annoncé en
// retard par le lecteur ne remet pas l'ancien morceau à l'écran.
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/player/data/audio_player_service.dart';

void main() {
  test('rien ne charge : tout index est accepté', () {
    expect(
      AudioPlayerService.acceptIndexDuringLoad(pending: null, index: 3),
      isTrue,
    );
  });

  test('en chargement : seul l’index de départ de la nouvelle file', () {
    expect(
      AudioPlayerService.acceptIndexDuringLoad(pending: 12, index: 3),
      isFalse,
    );
    expect(
      AudioPlayerService.acceptIndexDuringLoad(pending: 12, index: 12),
      isTrue,
    );
  });
}
