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
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/desktop/providers/player_commands.dart';
import 'package:musync/features/lyrics/romanization/romanization_provider.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/widgets/karaoke_separators.dart';
import 'package:musync/features/player/ui/widgets/player_controls.dart';
import 'package:musync/features/settings/data/lyrics_appearance.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';
import 'package:musync/features/settings/providers/playback_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shown in place of an instrumental passage.
const String _instrumental = '♪';

/// The words of [line] as Musync itself lights them, and how many have started
/// once the one numbered [wordIndex] has. None when they are not those of the
/// text: the line then lights as a whole.
({List<FloatingWord> words, int reached}) floatingWords(
  LyricLine line,
  int? wordIndex,
) {
  if (karaokeWordSeparators(line) == null) return (words: const [], reached: 0);
  final words = <FloatingWord>[];
  var reached = 0;
  for (final unit in karaokeWordUnits(line)) {
    final from = line.text.indexOf(
      unit.text,
      words.isEmpty ? 0 : words.last.to,
    );
    words.add((
      from: from,
      to: from + unit.text.length,
      start: unit.start.inMilliseconds,
      end: unit.end.inMilliseconds,
    ));
    if (unit.firstIndex <= (wordIndex ?? -1)) reached = words.length;
  }
  return (words: words, reached: reached);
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
      final shown = ref.watch(shownLyricsProvider);
      final raw = shown.song?.id == song?.id ? shown.synced : null;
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
      final (:words, :reached) = line == null || !appearance.karaokeAnimations
          ? (words: const <FloatingWord>[], reached: 0)
          : floatingWords(
              line,
              word?.lineIndex == index ? word?.wordIndex : null,
            );
      const plain = FloatingLyricsContent();
      return FloatingLyricsContent(
        title: song?.title ?? '',
        artist: song?.artist ?? '',
        line: line == null ? null : (text.isEmpty ? _instrumental : line.text),
        index: index,
        words: words,
        reached: reached,
        isSwept:
            appearance.karaokeAnimationStyle == KaraokeAnimationStyle.sweep,
        // Asked for at each new word: often enough for the window's own clock.
        position:
            (ref.watch(audioPlayerServiceProvider).position +
                    ref.watch(lyricsOffsetProvider))
                .inMilliseconds,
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

  /// What was asked for, one after the other: F pressed twice opens and closes.
  Future<void> _changes = Future.value();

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

  Future<void> toggle() => _changes = _changes.then((_) => _toggle());

  Future<void> _toggle() async {
    if (!_window.isAvailable) return;
    final prefs = await SharedPreferences.getInstance();
    if (state) {
      _content?.close();
      _content = null;
      state = false;
      await _window.closeLyrics();
    } else if (ref.read(currentSongProvider) == null) {
      _say('Aucun morceau en cours : lancez d’abord un morceau.');
    } else {
      await _open(prefs);
      if (state) _leaveThePlace();
    }
    await prefs.setBool(shownKey, state);
  }

  /// As on the phone: the song plays, and only its lyrics stay in sight.
  void _leaveThePlace() {
    final player = ref.read(audioPlayerServiceProvider);
    if (!player.isPlaying) unawaited(PlayerControls.run(player.play));
    ref.read(fullScreenProvider.notifier).leave();
    unawaited(_window.minimize());
  }

  void _say(String message) =>
      appMessengerKey.currentState?.showOnly(SnackBar(content: Text(message)));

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
      _say('Les paroles flottantes n’ont pas pu s’ouvrir.');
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
    switch (event.value) {
      // The window has only just started: what was sent so far is lost.
      case 'ready':
        ref.invalidate(floatingLyricsContentProvider);
        if (_content?.read() case final content?) _send(content);
      case 'open':
        unawaited(_window.reveal());
      case 'close':
        if (state) unawaited(toggle());
      case final command:
        runPlayerCommand(ref, command);
    }
  }

  Future<void> _saveFrame(Object? frame) async {
    if (frame is! List || frame.length != 4) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(frameKey, [for (final side in frame) '$side']);
  }
}
