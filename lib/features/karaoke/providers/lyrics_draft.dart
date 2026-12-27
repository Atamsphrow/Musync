/// PC : les paroles que Musync est en train d'écrire, à lire sans attendre
/// qu'elles soient finies.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';

/// What there is so far of the [lyrics] of [song].
typedef LyricsDraft = ({Song song, GeneratedLyrics lyrics});

final lyricsDraftProvider = StateProvider<LyricsDraft?>((ref) => null);
