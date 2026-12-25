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
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:path/path.dart' as p;

/// The libraries the calculations are made with, by their full paths: beside
/// Musync's own program. The variables are for the trials on Linux.
final karaokeLibrariesProvider =
    Provider<({String onnxRuntime, String libmpv})>((ref) {
      final folder = p.dirname(Platform.resolvedExecutable);
      final environment = Platform.environment;
      return (
        onnxRuntime:
            environment['MUSYNC_ORT'] ?? p.join(folder, 'onnxruntime.dll'),
        libmpv: environment['MUSYNC_LIBMPV'] ?? p.join(folder, 'libmpv-2.dll'),
      );
    });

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
  KaraokeWork(this.need, this.model, this._process);

  final KaraokeNeed need;

  /// What it is done with.
  final KaraokeModel model;
  final KaraokeProcess _process;

  Song get song => need.song;
  Stream<WorkerEvent> get events => _process.events;

  Future<void> stop() => _process.stop();
}

class VoiceWork extends KaraokeWork {
  VoiceWork(
    super.need,
    super.model,
    super.process, {
    required void Function() onTick,
  }) : _clock = Timer.periodic(_every, (_) => onTick());

  /// How often the worker is told where the ear is, when nothing happens.
  static const Duration _every = Duration(seconds: 5);

  final Timer _clock;

  /// Null until the song is decoded.
  RemovalProgress? progress;

  void follow(ListeningPosition position) => _process.follow(position);

  @override
  Future<void> stop() {
    _clock.cancel();
    return super.stop();
  }
}

class LyricsWork extends KaraokeWork {
  LyricsWork(super.need, super.model, super.process, this.lines);

  /// The text of the file, which the lyrics are made from.
  final List<String> lines;

  /// How much is done, from 0 to 1.
  double listened = 0;
  WrittenLyrics? lyrics;
}

final karaokeWorkshopProvider = FutureProvider<KaraokeWorkshop>(
  (ref) async => KaraokeWorkshop(
    instrumentals: await ref.watch(instrumentalCacheProvider.future),
    lyrics: await ref.watch(generatedLyricsStoreProvider.future),
    models: await ref.watch(modelStoreProvider.future),
    libraries: ref.watch(karaokeLibrariesProvider),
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
    required this._startProcess,
  });

  final InstrumentalCache instrumentals;
  final GeneratedLyricsStore lyrics;
  final ModelStore _models;
  final ({String onnxRuntime, String libmpv}) _libraries;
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

  /// Has a process of its own see to [need]. The instrumental of [heard],
  /// which is being listened to, stays whatever happens.
  Future<KaraokeWork> start(
    KaraokeNeed need, {
    required Song? heard,
    required void Function() onTick,
  }) => switch (need.task) {
    .voice => _removeVoice(need, heard, onTick),
    .lyrics => _writeLyrics(need),
  };

  Future<VoiceWork> _removeVoice(
    KaraokeNeed need,
    Song? heard,
    void Function() onTick,
  ) async {
    const model = KaraokeModel.voice;
    final files = instrumentals.filesOf(need.song);
    instrumentals.trim(kept: heard);
    final job = RemoveVoiceJob(
      onnxRuntime: _libraries.onnxRuntime,
      model: _models.pathOf(model, model.files.single),
      libmpv: _libraries.libmpv,
      song: MediaKitPlayer.mpvPath(need.song.filePath),
      folder: files.folder,
      name: files.name,
    );
    return VoiceWork(need, model, await _start(job), onTick: onTick);
  }

  Future<LyricsWork> _writeLyrics(KaraokeNeed need) async {
    final model = lyricsModel ?? KaraokeModel.lightLyrics;
    final own = await Id3Reader.readLyricsFrames(need.song.filePath);
    final lines = sungLinesOf(own.unsynced?.text);
    final [encoder, decoder, vocabulary] = [
      for (final file in model.files) _models.pathOf(model, file),
    ];
    final job = WriteLyricsJob(
      onnxRuntime: _libraries.onnxRuntime,
      isPrecise: model == KaraokeModel.preciseLyrics,
      encoder: encoder,
      decoder: decoder,
      vocabulary: vocabulary,
      voice: instrumentals.filesOf(need.song).voice.path,
      known: lines.isEmpty ? null : lines,
      language: need.language,
    );
    return LyricsWork(need, model, await _start(job), lines);
  }

  Future<KaraokeProcess> _start(WorkerJob job) =>
      KaraokeProcess.start(_startProcess, job);
}
