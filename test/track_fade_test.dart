// Fondu entre morceaux : la courbe de gain, et le réglage enregistré.
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/settings/data/playback_settings.dart';

double _gain(
  int positionS, {
  int durationS = 200,
  int fadeS = 6,
  bool fadeOut = true,
  bool fadeIn = false,
}) =>
    AudioPlayerService.trackFadeGain(
      position: Duration(seconds: positionS),
      duration: Duration(seconds: durationS),
      fade: Duration(seconds: fadeS),
      fadeOut: fadeOut,
      fadeIn: fadeIn,
    );

void main() {
  group('gain', () {
    test('désactivé : toujours plein', () {
      expect(_gain(199, fadeS: 0), 1.0);
    });

    test('plein au milieu, descend sur la fin, silence au bout', () {
      expect(_gain(100), 1.0);
      expect(_gain(194), 1.0);
      expect(_gain(197), closeTo(0.25, 1e-9)); // reste 3 s sur 6 : ½²
      expect(_gain(200), 0.0);
    });

    test('sans morceau suivant ni boucle : la fin ne descend pas', () {
      expect(_gain(198, fadeOut: false), 1.0);
    });

    test('après un passage automatique : le début monte', () {
      expect(_gain(0, fadeIn: true), 0.0);
      expect(_gain(3, fadeIn: true), closeTo(0.25, 1e-9));
      expect(_gain(6, fadeIn: true), 1.0);
      // Après un saut manuel (pas de fondu entrant) : plein tout de suite.
      expect(_gain(0), 1.0);
    });

    test('morceau trop court : pas de fondu de sortie', () {
      expect(_gain(9, durationS: 10), 1.0);
    });

    test('durée inconnue : pas de fondu de sortie', () {
      expect(
        AudioPlayerService.trackFadeGain(
          position: const Duration(seconds: 199),
          duration: null,
          fade: const Duration(seconds: 6),
          fadeOut: true,
          fadeIn: false,
        ),
        1.0,
      );
    });
  });

  group('fondu entrant', () {
    bool decide({
      bool autoAdvance = true,
      double gainBefore = 0.0,
      bool loopOne = false,
      bool otherFadeRunning = false,
    }) =>
        AudioPlayerService.shouldFadeIn(
          autoAdvance: autoAdvance,
          gainBefore: gainBefore,
          loopOne: loopOne,
          otherFadeRunning: otherFadeRunning,
        );

    test('seulement après une vraie fin en fondu', () {
      expect(decide(), isTrue);
      // Morceau trop court pour descendre : le suivant ne part pas du silence.
      expect(decide(gainBefore: 1.0), isFalse);
      expect(decide(autoAdvance: false), isFalse);
      expect(decide(loopOne: true), isFalse);
      expect(decide(otherFadeRunning: true), isFalse);
    });
  });

  group('réglage', () {
    test('aller-retour JSON, borné, clés indépendantes', () {
      const s = PlaybackSettings(lyricsOffsetMs: 120, trackFadeSeconds: 6);
      expect(PlaybackSettings.fromJson(s.toJson()), s);
      expect(
        PlaybackSettings.fromJson({'trackFadeSeconds': 99}).trackFadeSeconds,
        PlaybackSettings.maxTrackFadeSeconds,
      );
      // Un ancien fichier sans la clé : fondu désactivé, décalage gardé.
      final old = PlaybackSettings.fromJson({'lyricsOffsetMs': 250});
      expect(old.lyricsOffsetMs, 250);
      expect(old.trackFadeSeconds, 0);
      // Sans décalage : le fondu n'est plus perdu avec lui.
      expect(
        PlaybackSettings.fromJson({'trackFadeSeconds': 4}).trackFadeSeconds,
        4,
      );
    });
  });
}
