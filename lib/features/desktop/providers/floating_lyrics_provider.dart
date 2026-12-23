/// PC : les paroles flottantes, l'équivalent de la bulle du téléphone — une
/// petite fenêtre qui reste au-dessus des autres.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/platform/desktop_window.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/theme/artwork_scheme_provider.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:musync/features/desktop/floating/floating_lyrics_content.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shown in place of an instrumental passage.
const String _instrumental = '♪';

/// How many characters of [line] the words up to [wordIndex] cover — none yet
/// when it is null. Null when the words are not those of the text: the line
/// then lights as a whole.
int? sungLength(LyricLine line, int? wordIndex) {
  if (line.words.isEmpty) return null;
  var end = 0;
  var sung = 0;
  for (var i = 0; i < line.words.length; i++) {
    final word = line.words[i].text.trim();
    final start = line.text.indexOf(word, end);
    if (start < 0) return null;
    end = start + word.length;
    if (wordIndex != null && i <= wordIndex) sung = end;
  }
  return sung;
}

final floatingLyricsContentProvider =
    Provider.autoDispose<FloatingLyricsContent>((ref) {
      final song = ref.watch(currentSongProvider);
      final appearance = ref.watch(lyricsAppearanceProvider);
      final scheme = song == null
          ? null
          : ref
                .watch(
                  artworkSchemeProvider(
                    ArtworkSchemeRequest(
                      songId: song.id,
                      brightness: Brightness.dark,
                    ),
                  ),
                )
                .valueOrNull;

      // Tagged with its song: while the next lyrics load, these are still the
      // previous track's.
      final pair = ref.watch(currentLyricsProvider).valueOrNull;
      final raw = pair?.song?.id == song?.id ? pair?.synced : null;
      final hasLyrics = song != null && raw != null && raw.isNotEmpty;
      final index = hasLyrics
          ? ref.watch(currentLineIndexProvider).valueOrNull
          : null;
      final word = hasLyrics
          ? ref.watch(currentWordIndexProvider).valueOrNull
          : null;
      final lines = hasLyrics
          ? (appearance.karaokeAnimations
                    ? ref.watch(karaokeLyricsProvider(raw))
                    : raw)
                .lines
          : const <LyricLine>[];

      LyricLine? at(int i) => i >= 0 && i < lines.length ? lines[i] : null;
      final line = index == null ? null : at(index);
      final text = line?.text.trim() ?? '';
      const plain = FloatingLyricsContent();
      return FloatingLyricsContent(
        title: song?.title ?? '',
        artist: song?.artist ?? '',
        line: line == null ? null : (text.isEmpty ? _instrumental : line.text),
        sung: line == null || text.isEmpty || !appearance.karaokeAnimations
            ? null
            : sungLength(
                line,
                word?.lineIndex == index ? word?.wordIndex : null,
              ),
        next: at((index ?? -1) + 1)?.text.trim() ?? '',
        playing: ref.watch(isPlayingProvider),
        fontScale: appearance.fontScale,
        italic: appearance.italic,
        serif: appearance.fontStyle == LyricsFontStyle.stylized,
        color: appearance.bubbleColorMode == LyricsColorMode.materialYou
            ? scheme?.primary.toARGB32() ?? plain.color
            : plain.color,
        background: scheme?.surfaceContainer.toARGB32() ?? plain.background,
      );
    });

/// Whether the floating lyrics are shown. Kept from one launch to the next.
final floatingLyricsProvider = NotifierProvider<FloatingLyricsNotifier, bool>(
  FloatingLyricsNotifier.new,
);

class FloatingLyricsNotifier extends Notifier<bool> {
  static const String shownKey = 'desktop_floating_lyrics';
  static const String frameKey = 'desktop_floating_lyrics_frame';

  late DesktopWindow _window;
  ProviderSubscription<FloatingLyricsContent>? _content;

  bool get isAvailable => ref.read(desktopWindowProvider).isAvailable;

  @override
  bool build() {
    _window = ref.watch(desktopWindowProvider);
    final events = _window.events.listen(_onEvent);
    ref.onDispose(() => unawaited(events.cancel()));
    if (_window.isAvailable) unawaited(_restore());
    return false;
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(shownKey) ?? false) await _open(prefs);
  }

  Future<void> toggle() async {
    if (!_window.isAvailable) return;
    final prefs = await SharedPreferences.getInstance();
    if (state) {
      _content?.close();
      _content = null;
      state = false;
      await _window.closeLyrics();
    } else {
      await _open(prefs);
    }
    await prefs.setBool(shownKey, state);
  }

  Future<void> _open(SharedPreferences prefs) async {
    final frame = [
      for (final side in prefs.getStringList(frameKey) ?? const <String>[])
        ?int.tryParse(side),
    ];
    if (!await _window.openLyrics(frame.length == 4 ? frame : null)) {
      DebugLog.instance.warning(
        'Fenêtre',
        'La fenêtre des paroles flottantes ne s’est pas ouverte',
      );
      appMessengerKey.currentState?.showOnly(
        const SnackBar(
          content: Text('Les paroles flottantes n’ont pas pu s’ouvrir.'),
        ),
      );
      return;
    }
    state = true;
    _content?.close();
    _content = ref.listen(
      floatingLyricsContentProvider,
      (_, content) => _send(content),
      fireImmediately: true,
    );
  }

  void _send(FloatingLyricsContent content) =>
      unawaited(_window.sendLyrics(content.toMap()));

  void _onEvent(DesktopWindowEvent event) {
    if (event.name == 'lyricsFrame') {
      unawaited(_saveFrame(event.value));
      return;
    }
    if (event.name != 'lyricsEvent') return;
    final player = ref.read(audioPlayerServiceProvider);
    void run(Future<void> Function() action) =>
        unawaited(PlayerControls.run(action));
    switch (event.value) {
      // The window has only just started: what was sent so far is lost.
      case 'ready':
        if (_content?.read() case final content?) _send(content);
      case 'close':
        if (state) unawaited(toggle());
      case 'playPause':
        run(player.isPlaying ? player.pause : player.play);
      case 'next':
        run(player.next);
      case 'previous':
        run(player.previous);
    }
  }

  Future<void> _saveFrame(Object? frame) async {
    if (frame is! List || frame.length != 4) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(frameKey, [for (final side in frame) '$side']);
  }
}
