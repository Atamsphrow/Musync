// Le bouton de la bulle de paroles dans la notification, à la place de Stop.
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/bubble/providers/notification_bubble_button.dart';

void main() {
  test('inactif : « Paroles partout », action personnalisée', () {
    final control = bubbleControl(active: false);
    expect(control.action, MediaAction.custom);
    expect(control.customAction?.name, startsWith(kToggleBubbleAction));
    expect(control.label, 'Paroles partout');
    expect(control.androidIcon, 'drawable/ic_notification_bubble');
  });

  test('actif : « Arrêter Paroles partout », icône barrée', () {
    final control = bubbleControl(active: true);
    expect(control.label, 'Arrêter Paroles partout');
    expect(control.androidIcon, 'drawable/ic_notification_bubble_off');
  });

  test('chaque état a son propre nom d’action, pour que le bouton change',
      () {
    expect(
      bubbleControl(active: true).customAction?.name,
      isNot(bubbleControl(active: false).customAction?.name),
    );
    expect(
      lockLyricsControl(open: true).customAction?.name,
      isNot(lockLyricsControl(open: false).customAction?.name),
    );
    expect(lockLyricsControl(open: true).label, 'Quitter la veille paroles');
  });
}
