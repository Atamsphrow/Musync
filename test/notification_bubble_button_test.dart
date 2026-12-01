// Le bouton de la bulle de paroles dans la notification, à la place de Stop.
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/bubble/providers/notification_bubble_button.dart';

void main() {
  test('bulle masquée : « Afficher la bulle », action personnalisée', () {
    final control = bubbleControl(active: false);
    expect(control.action, MediaAction.custom);
    expect(control.customAction?.name, kToggleBubbleAction);
    expect(control.label, 'Afficher la bulle');
    expect(control.androidIcon, 'drawable/ic_notification_bubble');
  });

  test('bulle affichée : « Masquer la bulle », icône barrée', () {
    final control = bubbleControl(active: true);
    expect(control.label, 'Masquer la bulle');
    expect(control.androidIcon, 'drawable/ic_notification_bubble_off');
  });
}
