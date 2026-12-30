/// PC : le temps que met cet ordinateur à enlever la voix d'un passage. Le
/// savoir d'avance évite, au début d'un morceau, de s'attaquer à un passage qui
/// serait prêt trop tard.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final voicePaceProvider = AsyncNotifierProvider<VoicePaceNotifier, Duration?>(
  VoicePaceNotifier.new,
);

/// Null until the voice of a first song was taken away.
class VoicePaceNotifier extends AsyncNotifier<Duration?> {
  static const String _key = 'karaoke_voice_pace';

  /// Under this share of it, a change makes no difference.
  static const double _tolerance = 0.1;

  @override
  Future<Duration?> build() async {
    final prefs = await SharedPreferences.getInstance();
    final pace = prefs.getInt(_key);
    return pace == null ? null : Duration(milliseconds: pace);
  }

  /// Remembers that it takes [pace], as of now.
  Future<void> keep(Duration pace) async {
    final known = await future;
    if (known != null && (pace - known).abs() <= known * _tolerance) return;
    state = AsyncData(pace);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_key, pace.inMilliseconds);
  }
}
