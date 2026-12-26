// Notification réduite : avec le bouton bulle, il prend la place de
// « précédent » (bulle, lecture/pause, suivant) ; sans lui, la disposition
// habituelle.
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_background/just_audio_background.dart';

void main() {
  const bubble = MediaControl(
    androidIcon: 'drawable/ic_notification_bubble',
    label: 'Afficher la bulle',
    action: MediaAction.custom,
    customAction: CustomMediaAction(name: 'musync_toggle_bubble'),
  );

  test('avec la bulle : bulle, lecture, suivant', () {
    final controls = [
      bubble,
      MediaControl.pause,
      MediaControl.skipToNext,
      JustAudioBackground.previousAsCustom,
    ];
    expect(compactIndicesFor(controls), [0, 1, 2]);
    // « Précédent » n'est plus une action standard : Android 13+ laisse
    // alors sa place au premier bouton personnalisé, la bulle.
    expect(
      controls.where((c) => c.action == MediaAction.skipToPrevious),
      isEmpty,
    );
  });

  test('sans la bulle : précédent, lecture, suivant (Stop exclu)', () {
    final controls = [
      MediaControl.skipToPrevious,
      MediaControl.play,
      MediaControl.stop,
      MediaControl.skipToNext,
    ];
    expect(compactIndicesFor(controls), [0, 1, 3]);
  });
}
