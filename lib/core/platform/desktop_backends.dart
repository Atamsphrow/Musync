/// PC : ce qui remplace les services d'Android au démarrage.
library;

import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/desktop/desktop_audio_query.dart';
import 'package:on_audio_query_platform_interface/on_audio_query_platform_interface.dart';

/// The audio engine (libmpv) and the folder-based library. Before any
/// AudioPlayer and any scan.
void startDesktopBackends() {
  OnAudioQueryPlatform.instance = DesktopAudioQuery();
  // The next track is opened before the current one ends: no silence between
  // the two. No pitch control: Musync never changes it, and it costs quality.
  JustAudioMediaKit.prefetchPlaylist = true;
  JustAudioMediaKit.pitch = false;
  JustAudioMediaKit.title = 'Musync';
  try {
    JustAudioMediaKit.ensureInitialized();
  } on Exception catch (error, stack) {
    // Without its library nothing can play, but the lyrics still can be read
    // and written — and the Journal must say why.
    DebugLog.instance.error(
      'Audio',
      'Le moteur audio n’a pas démarré',
      error: error,
      stackTrace: stack,
    );
  }
}
