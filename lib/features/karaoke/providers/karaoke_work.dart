/// PC : les travaux du karaoké, chacun dans un processus à part.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_media_kit/mediakit_player.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/data/model_store.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/graphics_card.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/voice_pace.dart';
import 'package:musync/features/library/data/models/song.dart';

enum KaraokeTask {
  /// To make the instrumental, and set the voice apart.
  voice,

  /// To write the lyrics from the voice.
  lyrics,
}

/// [task], to be done for [song]; in [language] when the user chose it.
typedef KaraokeNeed = ({Song song, KaraokeTask task, String? language});

/// A need being seen to.
sealed class KaraokeWork {
  KaraokeWork(
    this.need,
    this.model,
    this.card,
    this._process, {
    this.lyrics,
    required void Function() onTick,
  }) : _clock = Timer.periodic(_every, (_) => onTick());

  /// How often the worker is told where the ear is, when nothing happens.
  static const Duration _every = Duration(seconds: 5);

  final KaraokeNeed need;

  /// What it is done with.
  final KaraokeModel model;

  /// The graphics card, if it may be used.
  final CardUse? card;

  /// The lyrics still being written, if any.
  LyricsToWrite? lyrics;

  /// The name of the card while it is being tried.
  String? trying;
  final KaraokeProcess _process;
  final Timer _clock;

  Song get song => need.song;
  Stream<WorkerEvent> get events => _process.events;

  /// All that it sees to.
  Set<KaraokeNeed> get needs => {need, ?lyrics?.need};

  bool covers(KaraokeNeed need) => needs.contains(need);

  void follow(ListeningPosition position) => _process.tell(position);

  Future<void> stop() {
    _clock.cancel();
    return _process.stop();
  }
}

/// Sets the voice apart, and writes the lyrics as it comes, if asked to.
class VoiceWork extends KaraokeWork {
  VoiceWork(
    super.need,
    super.model,
    super.card,
    super.process, {
    super.lyrics,
    this._pace,
    required super.onTick,
  });

  /// How long a segment is expected to take, if known.
  final Duration? _pace;

  /// Null until the song is decoded.
  RemovalProgress? progress;

  void open(InstrumentalOpened opened) =>
      progress = RemovalProgress(opened, pace: _pace);

  /// Has other [lyrics] written from now on, or none any more.
  void write(LyricsToWrite? lyrics) {
    this.lyrics = lyrics;
    _process.tell(LyricsOrder(lyrics?.brief));
  }
}

/// Writes the lyrics from a voice that is there already.
class LyricsWork extends KaraokeWork {
  LyricsWork(
    super.need,
    super.model,
    super.card,
    super.process, {
    required LyricsToWrite super.lyrics,
    required super.onTick,
  });
}

/// The lyrics asked for by [need].
class LyricsToWrite {
  LyricsToWrite(this.need, this.model, this.lines, this.brief);

  final KaraokeNeed need;
  final KaraokeModel model;

  /// The text of the file, which they are made from.
  final List<String> lines;
  final LyricsBrief brief;

  /// How much is done, from 0 to 1.
  double done = 0;

  /// Whether they can be [written]: those asked for before may still come.
  bool accepts(WrittenLyrics written) =>
      brief.language == null || brief.language == written.language;
}

final karaokeWorkshopProvider = FutureProvider<KaraokeWorkshop>(
  (ref) async => KaraokeWorkshop(
    instrumentals: await ref.watch(instrumentalCacheProvider.future),
    lyrics: await ref.watch(generatedLyricsStoreProvider.future),
    models: await ref.watch(modelStoreProvider.future),
    libraries: ref.watch(karaokeLibrariesProvider),
    cardFor: (model) async =>
        (await ref.read(graphicsCardProvider.future)).useFor(model),
    usualPace: () => ref.read(voicePaceProvider.future),
    startProcess: ref.watch(karaokeProcessStarterProvider),
  ),
);

/// What is there already for each song, and what makes the rest.
class KaraokeWorkshop {
  const KaraokeWorkshop({
    required this.instrumentals,
    required this.lyrics,
    required this._models,
    required this._libraries,
    required this._cardFor,
    required this._usualPace,
    required this._startProcess,
  });

  final InstrumentalCache instrumentals;
  final GeneratedLyricsStore lyrics;
  final ModelStore _models;
  final KaraokeLibraries _libraries;
  final Future<CardUse?> Function(KaraokeModel) _cardFor;
  final Future<Duration?> Function() _usualPace;
  final Future<Process> Function() _startProcess;

  bool get canRemoveVoice => _models.has(KaraokeModel.voice);

  /// The best of the models that are there to write lyrics.
  KaraokeModel? get lyricsModel => const [
    KaraokeModel.preciseLyrics,
    KaraokeModel.lightLyrics,
  ].where(_models.has).firstOrNull;

  /// Whether [song] has no lyrics that follow the music, and the user did not
  /// say that it was to have none.
  Future<bool> lacksLyrics(Song song) async {
    final own = await Id3Reader.readLyricsFrames(song.filePath);
    if (own.synced?.isNotEmpty ?? false) return false;
    return await lyrics.read(song, sungLinesOf(own.unsynced?.text)) == null;
  }

  /// [song] is to have no lyrics but those of its file.
  Future<void> dropLyrics(Song song) async {
    final own = await Id3Reader.readLyricsFrames(song.filePath);
    await lyrics.write(song, sungLinesOf(own.unsynced?.text), null);
  }

  /// Has a process of its own see to [need], and to the [lyrics] along with
  /// the voice. The instrumentals of [kept], which are being listened to or
  /// about to be, stay whatever happens.
  Future<KaraokeWork> start(
    KaraokeNeed need, {
    KaraokeNeed? lyrics,
    required Set<Song> kept,
    required void Function() onTick,
  }) => switch (need.task) {
    .voice => _removeVoice(need, lyrics, kept, onTick),
    .lyrics => _writeLyrics(need, onTick),
  };

  /// What it takes to write the lyrics [need] is about.
  Future<LyricsToWrite> lyricsFor(KaraokeNeed need) async {
    final model = lyricsModel ?? KaraokeModel.lightLyrics;
    final own = await Id3Reader.readLyricsFrames(need.song.filePath);
    final lines = sungLinesOf(own.unsynced?.text);
    final [encoder, decoder, vocabulary] = [
      for (final file in model.files) _models.pathOf(model, file),
    ];
    final brief = LyricsBrief(
      isPrecise: model == KaraokeModel.preciseLyrics,
      encoder: encoder,
      decoder: decoder,
      vocabulary: vocabulary,
      known: lines.isEmpty ? null : lines,
      language: need.language,
    );
    return LyricsToWrite(need, model, lines, brief);
  }

  Future<VoiceWork> _removeVoice(
    KaraokeNeed need,
    KaraokeNeed? lyricsNeed,
    Set<Song> kept,
    void Function() onTick,
  ) async {
    const model = KaraokeModel.voice;
    final files = instrumentals.filesOf(need.song);
    instrumentals.trim(kept: kept);
    final card = await _cardFor(model);
    // The processor begins alone.
    final pace = card?.processorTook ?? await _usualPace();
    final lyrics = lyricsNeed == null ? null : await lyricsFor(lyricsNeed);
    final job = RemoveVoiceJob(
      onnxRuntime: _libraries.onnxRuntime,
      card: card,
      model: _models.pathOf(model, model.files.single),
      libmpv: _libraries.libmpv,
      song: MediaKitPlayer.mpvPath(need.song.filePath),
      folder: files.folder,
      name: files.name,
      pace: pace,
      lyrics: lyrics?.brief,
    );
    return VoiceWork(
      need,
      model,
      card,
      await _start(job),
      lyrics: lyrics,
      pace: pace,
      onTick: onTick,
    );
  }

  Future<LyricsWork> _writeLyrics(
    KaraokeNeed need,
    void Function() onTick,
  ) async {
    final lyrics = await lyricsFor(need);
    final card = await _cardFor(lyrics.model);
    final job = WriteLyricsJob(
      onnxRuntime: _libraries.onnxRuntime,
      card: card,
      lyrics: lyrics.brief,
      voice: instrumentals.filesOf(need.song).voice.path,
    );
    return LyricsWork(
      need,
      lyrics.model,
      card,
      await _start(job),
      lyrics: lyrics,
      onTick: onTick,
    );
  }

  Future<KaraokeProcess> _start(WorkerJob job) =>
      KaraokeProcess.start(_startProcess, job);
}
