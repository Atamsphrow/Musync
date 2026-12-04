import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/id3/lrc_parser.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

/// Simple = the text alone (USLT). Synchronisé = the text with timestamps
/// (SYLT). The toggle mirrors Musicolet's.
enum SyncMode { simple, synced }

@immutable
class SyncEditorState {
  /// Lines in **reading order**, which is not necessarily timestamp order
  /// while the user is part-way through timing a song. Sorting only happens
  /// when the result is converted to [SyncedLyrics] on save.
  final List<LyricLine> lines;

  final SyncMode mode;

  /// The line the stamp button will time next. This is the whole editor: the
  /// user plays the track and taps once per line as it comes.
  final int cursor;

  /// Sum of the global nudges applied this session, for the offset readout.
  /// Reset by a save — it describes the pending change, not the file.
  final Duration globalOffset;

  /// Shifts applied from a line on, by that line's index — the « Décaler à
  /// partir d'ici » window's own readout. Kept apart from [globalOffset] so
  /// the two windows can each shift (and undo) their own part, and one save
  /// writes both. Reset by a save, like [globalOffset].
  final Map<int, Duration> partialOffsets;

  final bool isLoading;
  final bool isSaving;
  final bool hasChanges;

  const SyncEditorState({
    this.lines = const [],
    this.mode = SyncMode.synced,
    this.cursor = 0,
    this.globalOffset = Duration.zero,
    this.partialOffsets = const {},
    this.isLoading = true,
    this.isSaving = false,
    this.hasChanges = false,
  });

  SyncEditorState copyWith({
    List<LyricLine>? lines,
    SyncMode? mode,
    int? cursor,
    Duration? globalOffset,
    Map<int, Duration>? partialOffsets,
    bool? isLoading,
    bool? isSaving,
    bool? hasChanges,
  }) {
    return SyncEditorState(
      lines: lines ?? this.lines,
      mode: mode ?? this.mode,
      cursor: cursor ?? this.cursor,
      globalOffset: globalOffset ?? this.globalOffset,
      partialOffsets: partialOffsets ?? this.partialOffsets,
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      hasChanges: hasChanges ?? this.hasChanges,
    );
  }

  bool get isEmpty => lines.isEmpty;

  /// Timestamp-ordered view, for playback highlighting and for saving.
  SyncedLyrics get asSyncedLyrics => SyncedLyrics(lines);

  /// The plain-text side, written to USLT alongside SYLT.
  ///
  /// LRC-formatted as soon as anything is timed, because that is where players
  /// which ignore SYLT go looking for the timings — Musicolet among them. See
  /// `Id3Writer.writeLyrics`.
  ///
  /// Lines the user deliberately left untimed are emitted bare. They keep their
  /// place among the words without claiming a time they don't have, which is
  /// the whole point of being able to strip one: `[Refrain]` belongs in the
  /// lyric, but must never be sung at a particular second.
  UnsyncedLyrics get asUnsyncedLyrics {
    if (!lines.any((line) => line.isTimed)) {
      return UnsyncedLyrics(lines.map((l) => l.text).join('\n'));
    }

    return UnsyncedLyrics(
      [
        for (final line in lines)
          if (line.isTimed)
            '[${LrcParser.formatTimestamp(line.timestamp!)}]${line.text}'
          else
            line.text,
      ].join('\n'),
    );
  }
}

/// L113 : `StateNotifier`/`StateNotifierProvider` sont dépréciés dans
/// Riverpod 3 (déplacés vers `package:riverpod/legacy.dart`) — le notifier
/// utilise l'API `Notifier` de Riverpod 2, sans montée de version.
/// (`AutoDisposeFamilyNotifier`, pas `FamilyNotifier` : la variante
/// `autoDispose` du provider exige sa propre classe de base.)
class SyncEditorNotifier extends AutoDisposeFamilyNotifier<SyncEditorState, Song> {
  late final Song song;

  bool _disposed = false;

  @override
  SyncEditorState build(Song song) {
    this.song = song;
    ref.onDispose(() => _disposed = true);
    _load();
    return const SyncEditorState();
  }

  /// Reads what is already in the file. The file is the source of truth: the
  /// editor is always opened on a track whose lyrics were just embedded or are
  /// already there.
  Future<void> _load() async {
    final pair = await Id3Reader.readLyrics(song.filePath);
    if (_disposed) return;

    final synced = pair.synced;
    if (synced != null && synced.isNotEmpty) {
      // Les mots enregistrés (store app-side) sont recollés aux lignes
      // synchronisées : sans cela l'éditeur ouvrait des lignes sans mots,
      // et la sauvegarde ne les repassait pas au store.
      final store = ref.read(lyricsWordTimingsStoreProvider);
      final lines = await loadedLines(
        filePath: song.filePath,
        synced: synced,
        unsynced: pair.unsynced,
        store: store,
      );
      if (_disposed) return;
      state = state.copyWith(lines: lines, isLoading: false);
      return;
    }

    // Only plain lyrics: seed every line at zero so the user can time them.
    // That is exactly the "untimed → timed" path the editor exists for.
    final plain = pair.unsynced;
    state = state.copyWith(
      lines: plain == null ? const [] : _linesFromText(plain.text),
      mode: plain == null ? SyncMode.synced : SyncMode.simple,
      isLoading: false,
    );
  }

  /// Les lignes de l'éditeur pour un fichier qui a des paroles synchronisées :
  /// d'abord les lignes SYLT avec leurs mots rattachés (`attachWords`, les
  /// index du store correspondent aux lignes synchronisées, dans l'ordre),
  /// puis les lignes en plus venues de l'USLT, sans heure.
  ///
  /// Sans entrée au store, ou texte modifié depuis (hash différent),
  /// `attachWords` renvoie les paroles telles quelles : ligne seule.
  @visibleForTesting
  static Future<List<LyricLine>> loadedLines({
    required String filePath,
    required SyncedLyrics synced,
    required UnsyncedLyrics? unsynced,
    LyricsWordTimingsStore? store,
  }) async {
    final withWords = store == null
        ? synced
        : await store.attachWords(filePath, synced);

    // USLT can carry lines SYLT doesn't — untimed markers like [Refrain],
    // extra verses. They are not in `synced.lines`, so without this they
    // vanish from the file on the next save. Keep them as untimed lines:
    // they stay in the USLT text and out of SYLT.
    final syncedTexts = {for (final l in synced.lines) l.text};
    final extra = [
      for (final l in _linesFromText(unsynced?.text ?? ''))
        if (l.text.isNotEmpty && !syncedTexts.contains(l.text))
          l.withoutTimestamp(),
    ];
    return [...withWords.lines, ...extra];
  }

  /// Seeds the editor from plain text, honouring LRC prefixes if they are there.
  ///
  /// Pasting an LRC file into the simple editor is an ordinary thing to do, and
  /// keeping `[00:12.30]` as part of the lyric is exactly the failure T11
  /// describes: the brackets showed up on screen as words while the timestamp
  /// field stayed empty, so nothing could scroll or highlight.
  ///
  /// Text with no timings yields untimed lines rather than lines pinned at
  /// zero. They are two different claims — "not timed yet" and "timed, at the
  /// very start" — and only the first one is true here.
  static List<LyricLine> _linesFromText(String text) {
    final parsed = LrcParser.parse(text);
    if (parsed.isNotEmpty) return parsed.lines;

    return [
      for (final line in text.split('\n'))
        LyricLine(timestamp: null, text: line.trim()),
    ];
  }

  // ── Timing ──

  /// Donne [timestamp] à [line] et déplace ses mots du même écart.
  ///
  /// Les mots portent des heures ABSOLUES, mais le store les enregistre en
  /// décalage par rapport à l'heure de leur ligne : une ligne retimée dont
  /// les mots restent en place serait sauvée avec des décalages faux, et
  /// les mots ne suivraient plus leur ligne. Une ligne sans heure (mots
  /// gardés par `withoutTimestamp`) prend le début de son premier mot
  /// comme référence.
  @visibleForTesting
  static LyricLine retimedLine(LyricLine line, Duration timestamp) {
    if (line.words.isEmpty) return line.copyWith(timestamp: timestamp);
    final from = line.timestamp ?? line.words.first.start;
    final delta = timestamp - from;
    if (delta == Duration.zero) return line.copyWith(timestamp: timestamp);
    return line.copyWith(
      timestamp: timestamp,
      words: [
        for (final word in line.words)
          LyricWord(
            start: _floorAtZero(word.start + delta),
            duration: word.duration,
            text: word.text,
            isBackground: word.isBackground,
          ),
      ],
    );
  }

  /// The central gesture: stamp the cursor line at [position] and step on.
  ///
  /// Returns the line that was stamped, or null when the cursor has run off
  /// the end — the caller uses that to stop scrolling.
  int? stampCursorAt(Duration position) {
    final index = state.cursor;
    if (index < 0 || index >= state.lines.length) return null;

    _replaceLine(index, retimedLine(state.lines[index], position));
    state = state.copyWith(cursor: index + 1);
    return index;
  }

  void setCursor(int index) {
    state = state.copyWith(cursor: index.clamp(0, state.lines.length));
  }

  void updateTimestamp(int index, Duration timestamp) {
    if (index < 0 || index >= state.lines.length) return;
    _replaceLine(
      index,
      retimedLine(
        state.lines[index],
        timestamp.isNegative ? Duration.zero : timestamp,
      ),
    );
  }

  /// Puts one line back to un-timed and parks the cursor on it, so the next tap
  /// of *Caler* re-times exactly that line.
  ///
  /// This is the "retry this one" the spec asks for. Without it, a single
  /// mis-tapped line meant either living with it or redoing everything after.
  /// Same reason as [resetTimings]: this parked the line at `00:00.00` instead
  /// of clearing it, so a line the user had just said was wrong was left
  /// claiming to be sung at the start of the track.
  void resetLineTiming(int index) {
    if (index < 0 || index >= state.lines.length) return;
    clearTimestamp(index);
    state = state.copyWith(cursor: index);
  }

  /// Strips a line's time while keeping its words.
  ///
  /// For structural markers — `[Refrain]`, `[Pont]` — which belong to the lyric
  /// as text but must never be flashed up as though they were sung. The line
  /// stays in the plain text written to USLT and drops out of SYLT entirely.
  void clearTimestamp(int index) {
    if (index < 0 || index >= state.lines.length) return;
    _replaceLine(index, state.lines[index].withoutTimestamp());
  }

  /// Nudges one line, leaving the rest alone.
  void nudgeLine(int index, Duration delta) {
    if (index < 0 || index >= state.lines.length) return;
    final line = state.lines[index];
    if (!line.isTimed) return;
    updateTimestamp(index, line.timestamp! + delta);
  }

  /// Shifts every line at once. Tracks the running total so the readout says
  /// what has actually been applied instead of a hardcoded zero.
  void offsetAll(Duration delta) {
    if (state.lines.isEmpty) return;
    state = state.copyWith(
      lines: [for (final line in state.lines) _shifted(line, delta)],
      globalOffset: state.globalOffset + delta,
      hasChanges: true,
    );
  }

  /// The « Décaler à partir d'ici » window's ±: shifts line [from] and every
  /// line after it — words included — and leaves the earlier lines exactly
  /// as they are. From the first line it is the whole song ([offsetAll]).
  void offsetFrom(int from, Duration delta) {
    if (from <= 0) return offsetAll(delta);
    if (from >= state.lines.length || delta == Duration.zero) return;
    state = state.copyWith(
      lines: [
        for (var i = 0; i < state.lines.length; i++)
          if (i < from) state.lines[i] else _shifted(state.lines[i], delta),
      ],
      partialOffsets: {
        ...state.partialOffsets,
        from: (state.partialOffsets[from] ?? Duration.zero) + delta,
      },
      hasChanges: true,
    );
  }

  /// Undoes what [offsetFrom] shifted from [from] — and only that: a shift
  /// of the whole song made in the main window stays.
  void resetOffsetFrom(int from) {
    if (from <= 0) return resetOffset();
    final applied = state.partialOffsets[from];
    if (applied == null || applied == Duration.zero) return;
    offsetFrom(from, -applied);
    state = state.copyWith(
      partialOffsets: {...state.partialOffsets}..remove(from),
    );
  }

  /// [alignAllFrom], for the « à partir d'ici » window: line [index] is
  /// placed where it was heard, and the shift moves [from] and the lines
  /// after it only.
  Duration? alignFrom(int from, int index, Duration heardAt) {
    if (from <= 0) return alignAllFrom(index, heardAt);
    if (index < 0 || index >= state.lines.length) return null;
    final current = state.lines[index].timestamp;
    if (current == null) {
      updateTimestamp(index, heardAt);
      return null;
    }
    final delta = heardAt - current;
    if (delta != Duration.zero) offsetFrom(from, delta);
    return delta;
  }

  /// Shifts [index] and everything after it, leaving earlier lines alone.
  ///
  /// Used by the *Décaler* section's shift-from-here action, not by a line's own
  /// nudge buttons (those call [nudgeLine]). Nudging the
  /// first line therefore moves the whole song, which is the common case — a
  /// lyric sourced online is usually right relative to itself and simply starts
  /// early or late. Nudging further down fixes a track that drifts from a
  /// point, without disturbing the part already timed correctly.
  void nudgeFrom(int index, Duration delta) {
    if (index < 0 || index >= state.lines.length) return;

    final lines = <LyricLine>[
      for (var i = 0; i < state.lines.length; i++)
        if (i < index) state.lines[i] else _shifted(state.lines[i], delta),
    ];

    state = state.copyWith(
      lines: lines,
      // Only a shift of the whole song is a "global offset" as far as the
      // readout is concerned; a partial one would make the number a lie.
      globalOffset: index == 0
          ? state.globalOffset + delta
          : state.globalOffset,
      hasChanges: true,
    );
  }

  /// Re-times the whole song from a single line heard in place.
  ///
  /// The gesture the sync editor is really for, when a lyric is already timed
  /// but sits early or late as a block — which is what an LRC pulled off the
  /// internet almost always is. The user plays the track, waits for the moment
  /// line [index] should land, and taps once. The difference between where it
  /// *is* and where it was *heard* becomes a shift applied to every line, so
  /// the spacing already correct between lines survives untouched.
  ///
  /// Distinct from the nudge buttons: there the delta is dialled in by hand,
  /// here it is measured off the playhead.
  ///
  /// Returns the shift applied, or null when [index] had no time to measure
  /// against — in which case the line is simply stamped and the rest left be,
  /// since there is no drift to infer from a line that was never placed.
  Duration? alignAllFrom(int index, Duration heardAt) {
    if (index < 0 || index >= state.lines.length) return null;

    final current = state.lines[index].timestamp;
    if (current == null) {
      updateTimestamp(index, heardAt);
      return null;
    }

    final delta = heardAt - current;
    if (delta != Duration.zero) offsetAll(delta);
    return delta;
  }

  /// Undoes the accumulated global offset, putting the timings back where they
  /// were when the editor opened — without touching per-line nudges, which are
  /// not part of the running total.
  void resetOffset() {
    if (state.globalOffset == Duration.zero) return;
    final delta = -state.globalOffset;
    state = state.copyWith(
      lines: [for (final line in state.lines) _shifted(line, delta)],
      globalOffset: Duration.zero,
      hasChanges: true,
    );
  }

  /// Moves a line in time, floored at zero.
  ///
  /// An untimed line comes back untouched. There is no time to shift, and
  /// handing it one would quietly undo the user's decision to strip it — which
  /// is precisely what a `[Refrain]` marker is doing by having none.
  /// Les mots de la ligne suivent (voir [retimedLine]).
  static LyricLine _shifted(LyricLine line, Duration delta) => line.isTimed
      ? retimedLine(line, _floorAtZero(line.timestamp! + delta))
      : line;

  static Duration _floorAtZero(Duration d) => d.isNegative ? Duration.zero : d;

  /// Clears every timestamp without touching the text, so a badly timed file
  /// can be redone from scratch.
  ///
  /// Un-timed, not timed-at-zero. This wrote `Duration.zero` and so left every
  /// line reading `00:00.00` — which is a claim, and a false one: it says the
  /// whole song is sung at the very first instant. Saving that would have
  /// produced a SYLT with every line stacked on zero. `--:--.--` is what "no
  /// timing" looks like, and an untimed line drops out of SYLT on the way to the
  /// file while keeping its words in the plain frame.
  void resetTimings() {
    state = state.copyWith(
      lines: [for (final line in state.lines) line.withoutTimestamp()],
      cursor: 0,
      globalOffset: Duration.zero,
      partialOffsets: const {},
      hasChanges: true,
    );
  }

  // ── Text ──

  /// Le texte change, les mots restent (`copyWith` les conserve) : fusionner
  /// « Per co cet » en « Percocet » garde les trois fragments, et la
  /// sauvegarde les stocke sous le nouveau hash du texte.
  void updateLineText(int index, String text) {
    if (index < 0 || index >= state.lines.length) return;
    final line = state.lines[index];
    // Words that no longer spell the line are dropped with the edit: kept,
    // they would be saved against the new text and light the wrong words.
    // A change of spacing only keeps them.
    final stillFits = wordsFitText(line.words, text);
    _replaceLine(
      index,
      line.copyWith(text: text, words: stillFits ? line.words : const []),
    );
  }

  /// Replaces the whole lyric from pasted text (plan §3.3).
  ///
  /// A paste carrying its own `[mm:ss.xx]` timings — the Musicolet round-trip —
  /// is detected and parsed: the brackets become real timestamps, never visible
  /// text. The editor stays on its current tab — the user switches when they
  /// want to see the timings. Detection is per line and keeps every line, so a
  /// `[Refrain]` marker between two timed lines stays an untimed line instead
  /// of being dropped the way a whole-text [LrcParser.parse] would drop it.
  ///
  /// Pasted text without timings keeps the old contract: timestamps already set
  /// are kept line by line where the count allows, so fixing a typo in the
  /// third verse doesn't throw away the timing of the first two.
  ///
  /// Lines beyond what was there before arrive **untimed**. They used to arrive
  /// at `Duration.zero`, which reads as `00:00.00` and says the line is sung at
  /// the very first instant — a claim, and a false one, that would have gone
  /// straight into SYLT. Same correction as `resetTimings`.
  void replaceAllText(String text) {
    // A byte-order mark survives trim() and would sit in front of the first
    // line's timestamp, silently dropping that line's timing — the same trap
    // [LrcParser.parse] guards against.
    final content = text.startsWith('\uFEFF') ? text.substring(1) : text;

    // Clearing the field means deleting the lyrics, not keeping one empty
    // line: without this, ''.split('\n') yields [''], and the stale
    // timestamps preserved below would survive on it — the file would keep
    // a timing with no words, and the save would look like a no-op.
    if (content.trim().isEmpty) {
      state = state.copyWith(
        lines: const [],
        cursor: 0,
        hasChanges: true,
      );
      return;
    }

    final incoming = content.split('\n');

    if (incoming.any((line) => LrcParser.leadingTimestamps(line).isNotEmpty)) {
      final lines = <LyricLine>[];
      for (final raw in incoming) {
        final stamps = LrcParser.leadingTimestamps(raw);
        final words = LrcParser.stripTimestamps(raw);
        if (stamps.isEmpty) {
          // Untimed but real: a structural marker belongs to the lyric.
          // Pure empties are noise, the way [LrcParser.parse] treats them.
          if (words.isNotEmpty) {
            lines.add(LyricLine(timestamp: null, text: words));
          }
        } else {
          // One timed line per stamp: the repeated-chorus shape.
          for (final stamp in stamps) {
            lines.add(LyricLine(timestamp: stamp, text: words));
          }
        }
      }
      state = state.copyWith(
        lines: lines,
        // The timestamps are parsed and kept, but the mode is left alone:
        // typing in the Simple tab must not yank the user to the Synced tab.
        // They switch tabs themselves when they want to see the timings.
        cursor: state.cursor.clamp(0, lines.length),
        hasChanges: true,
      );
      return;
    }

    final lines = <LyricLine>[
      for (var i = 0; i < incoming.length; i++)
        LyricLine(
          timestamp: i < state.lines.length ? state.lines[i].timestamp : null,
          text: incoming[i].trim(),
        ),
    ];
    state = state.copyWith(
      lines: lines,
      cursor: state.cursor.clamp(0, lines.length),
      hasChanges: true,
    );
  }

  void insertLineAfter(int index) {
    final at = (index + 1).clamp(0, state.lines.length);
    final lines = List<LyricLine>.from(state.lines)
      ..insert(
        at,
        LyricLine(
          // A new line inherits the timestamp above it, so it lands in the
          // right place rather than jumping to the top of the song. With no line
          // above it there is nothing to inherit, and it stays untimed rather
          // than claiming the first instant.
          timestamp: index >= 0 && index < state.lines.length
              ? state.lines[index].timestamp
              : null,
          text: '',
        ),
      );
    state = state.copyWith(lines: lines, hasChanges: true);
  }

  void removeLine(int index) {
    if (index < 0 || index >= state.lines.length) return;
    final lines = List<LyricLine>.from(state.lines)..removeAt(index);
    // The cursor names a line, not a position in the list: removing a line
    // above it shifts every line after it down by one, and leaving the
    // number alone would stamp the wrong line next. (Removing the cursor's
    // own line is fine as-is: the next line slides into its place.)
    final cursor = index < state.cursor ? state.cursor - 1 : state.cursor;
    state = state.copyWith(
      lines: lines,
      cursor: cursor.clamp(0, lines.length),
      hasChanges: true,
    );
  }

  void setMode(SyncMode mode) => state = state.copyWith(mode: mode);

  void setSaving(bool saving) => state = state.copyWith(isSaving: saving);

  /// Called once the write has landed: the pending-change markers describe the
  /// gap between the editor and the file, and there is no longer one.
  void markSaved() => state = state.copyWith(
    hasChanges: false,
    isSaving: false,
    globalOffset: Duration.zero,
    partialOffsets: const {},
  );

  void _replaceLine(int index, LyricLine line) {
    final lines = List<LyricLine>.from(state.lines)..[index] = line;
    state = state.copyWith(lines: lines, hasChanges: true);
  }
}

/// Keyed by [Song] — which has value equality, so the notifier survives a
/// rebuild instead of being replaced (and leaked) on every frame.
final syncEditorProvider = NotifierProvider.autoDispose
    .family<SyncEditorNotifier, SyncEditorState, Song>(
      SyncEditorNotifier.new,
    );
