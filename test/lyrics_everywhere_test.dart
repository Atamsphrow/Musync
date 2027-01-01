// « Paroles partout » : actif quand la bulle OU la ligne de notification
// l'est ; l'arrêter éteint les deux.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/bubble/providers/lyrics_everywhere.dart';
import 'package:musync/features/settings/data/playback_settings.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';

class _Store extends PlaybackSettingsStore {
  @override
  Future<PlaybackSettings> load() async => const PlaybackSettings();
  @override
  Future<void> save(PlaybackSettings settings) async {}
}

void main() {
  test('la ligne de notification seule suffit à le dire actif', () async {
    final c = ProviderContainer(
      overrides: [playbackSettingsStoreProvider.overrideWithValue(_Store())],
    );
    addTearDown(c.dispose);
    expect(c.read(lyricsEverywhereActiveProvider), isFalse);
    await Future<void>.delayed(Duration.zero); // stored settings read
    await c
        .read(playbackSettingsProvider.notifier)
        .update(const PlaybackSettings(lyricsInNotification: true));
    expect(c.read(lyricsEverywhereActiveProvider), isTrue);
  });
}
