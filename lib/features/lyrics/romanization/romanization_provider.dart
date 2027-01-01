/// Les paroles montrées à l'écran : écrites, ou lues en lettres latines.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/romanization/chinese.dart';
import 'package:musync/features/lyrics/romanization/japanese.dart';
import 'package:musync/features/lyrics/romanization/romanizer.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/settings/providers/lyrics_appearance_provider.dart';

const String _folder = 'assets/romanization';

/// What each kind of song needs, read once and only when such a song plays.
final romanizerProvider = FutureProvider.family<Romanizer, ReadingTable>((
  ref,
  table,
) async {
  Future<Uint8List> load(String name) async {
    final data = await rootBundle.load('$_folder/$name');
    return Uint8List.sublistView(data);
  }

  switch (table) {
    case ReadingTable.none:
      return const Romanizer();
    case ReadingTable.japanese:
      final packed = await load('ja.gz');
      return Isolate.run(() => japaneseRomanizer(packed));
    case ReadingTable.chinese:
      final packed = await load('zh.gz');
      return Isolate.run(() => chineseRomanizer(packed));
  }
});

@visibleForTesting
Romanizer japaneseRomanizer(Uint8List packed) => Romanizer(
  japanese: JapaneseReader.parse(Uint8List.fromList(gzip.decode(packed))),
);

@visibleForTesting
Romanizer chineseRomanizer(Uint8List packed) =>
    Romanizer(chinese: ChineseReader.parse(utf8.decode(gzip.decode(packed))));

/// How the lyrics [text] is to be read, null when it is shown as it is
/// written: the setting is off, it is in Latin letters already, or its
/// table is still on its way.
final _romanizerForProvider = Provider.autoDispose.family<Romanizer?, String>((
  ref,
  text,
) {
  final isOn = ref.watch(
    lyricsAppearanceProvider.select((it) => it.romanizeLyrics),
  );
  final table = isOn ? readingTableOf(text) : null;
  if (table == null) return null;
  return ref.watch(romanizerProvider(table)).valueOrNull;
});

/// [SyncedLyrics] as the screen shows them. Same lines, same times: a line
/// index means the same line in both. Never to be written anywhere.
final shownSyncedProvider = Provider.autoDispose
    .family<SyncedLyrics, SyncedLyrics>((ref, lyrics) {
      final romanizer = ref.watch(_romanizerForProvider(lyrics.toPlainText()));
      return romanizer?.lyrics(lyrics) ?? lyrics;
    });

/// The same for lyrics without times.
final shownTextProvider = Provider.autoDispose.family<String, String>(
  (ref, text) => ref.watch(_romanizerForProvider(text))?.text(text) ?? text,
);

/// Those of the song playing, with the song they belong to: while the next
/// ones load, these are still the previous song's.
final shownLyricsProvider = Provider<({Song? song, SyncedLyrics? synced})>((
  ref,
) {
  final lyrics = ref.watch(currentLyricsProvider).valueOrNull;
  final synced = lyrics?.synced;
  return (
    song: lyrics?.song,
    synced: synced == null ? null : ref.watch(shownSyncedProvider(synced)),
  );
});
