/// PC : Whisper (OpenAI, licence MIT) : il écoute une voix, puis lit ou écrit
/// des paroles en regardant ce qu'il a entendu.
library;

import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/heavy_network.dart';
import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';

/// The size of a network, and which of its « attention heads » follow the
/// singer from word to word: (layer, head), as published with it.
enum WhisperSize {
  /// « small ».
  light(80, 12, 12, 768, [
    (5, 3), (5, 9), (8, 0), (8, 4), (8, 7), (8, 8), (9, 0), (9, 7), (9, 9), //
    (10, 5),
  ]),

  /// « large-v3-turbo ».
  precise(128, 4, 20, 1280, [
    (2, 4),
    (2, 11),
    (3, 3),
    (3, 6),
    (3, 11),
    (3, 14),
  ]);

  const WhisperSize(
    this.bands,
    this.layers,
    this.heads,
    this.width,
    this.followers,
  );

  final int bands;
  final int layers;
  final int heads;
  final int width;
  final List<(int, int)> followers;
}

class WhisperModel {
  WhisperModel(
    this._runtime,
    this.size, {
    required String encoder,
    required String decoder,
    GraphicsCard? card,
  }) : _spectrogram = MelSpectrogram(size.bands),
       _encoder = HeavyNetwork(_runtime, encoder, card: card),
       _decoderPath = decoder;

  final OnnxRuntime _runtime;
  final WhisperSize size;
  final MelSpectrogram _spectrogram;
  final HeavyNetwork _encoder;
  final String _decoderPath;
  OnnxSession? _openDecoder;

  /// Always on the processor: its many small steps gain nothing elsewhere.
  /// Not opened before there is something to read: the card's trial takes
  /// memory enough.
  OnnxSession get _decoder => _openDecoder ??= _runtime.openModel(
    _decoderPath,
    // Runs this file's 8-bit parts as they are: rewriting them for the
    // processor takes longer than it saves.
    config: const {'session.disable_quant_qdq': '1'},
  );

  /// Listens to [sound], 30 seconds at most. To be disposed of.
  OnnxTensor listen(Float32List sound) {
    final picture = _runtime.floats(_pictureShape);
    try {
      _spectrogram.draw(sound, picture.floats);
      return _encoder.run({'input_features': picture}, _heard).single;
    } finally {
      picture.dispose();
    }
  }

  List<int> get _pictureShape => [1, size.bands, MelSpectrogram.columns];
  static const List<String> _heard = ['last_hidden_state'];

  /// As [HeavyNetwork.tryCard], for what [listen] does.
  Future<CardTrial> tryCard(GraphicsCard card) =>
      _encoder.tryCard(card, {'input_features': _pictureShape}, _heard);

  void dispose() {
    _encoder.dispose();
    _openDecoder?.dispose();
  }
}

/// One reading of what [WhisperModel.listen] heard, token after token.
class WhisperReading {
  WhisperReading(this._model, this._heard);

  final WhisperModel _model;
  final OnnxTensor _heard;

  /// What was read so far, as the network keeps it.
  final Map<String, OnnxTensor> _past = {};

  /// How long a step of what was heard lasts, in seconds.
  static const double step = 0.02;

  /// Reads [tokens], and returns the odds of every token after each of them,
  /// as logarithms up to a constant. With [followSinger], [attention] says
  /// afterwards where each one was looked for.
  List<Float32List> read(List<int> tokens, {bool followSinger = false}) {
    final (runtime, size) = (_model._runtime, _model.size);
    final isFirst = _past.isEmpty;
    final parts = [
      for (var layer = 0; layer < size.layers; layer++)
        for (final part in ['decoder.key', 'decoder.value']) '$layer.$part',
    ];
    final fixedParts = [
      for (var layer = 0; layer < size.layers; layer++)
        for (final part in ['encoder.key', 'encoder.value']) '$layer.$part',
    ];
    if (isFirst) {
      for (final part in [...parts, ...fixedParts]) {
        _past[part] = runtime.floats([
          1, size.heads, 0, size.width ~/ size.heads, //
        ]);
      }
    }
    final layers = {
      if (followSinger)
        for (final (layer, _) in size.followers) layer,
    };
    // What does not depend on the tokens is worked out by the first run only.
    final kept = isFirst ? [...parts, ...fixedParts] : parts;
    final ids = runtime.integers(tokens, [1, tokens.length]);
    final goesOn = runtime.boolean(!isFirst);
    final List<OnnxTensor> results;
    try {
      results = _model._decoder.run(
        {
          'input_ids': ids,
          'encoder_hidden_states': _heard,
          'use_cache_branch': goesOn,
          for (final MapEntry(:key, :value) in _past.entries)
            'past_key_values.$key': value,
        },
        [
          'logits',
          for (final part in kept) 'present.$part',
          for (final layer in layers) 'cross_attentions.$layer',
        ],
      );
    } finally {
      ids.dispose();
      goesOn.dispose();
    }
    for (final (i, part) in kept.indexed) {
      _past[part]!.dispose();
      _past[part] = results[1 + i];
    }
    final logits = results.first;
    final count = logits.shape.last;
    final odds = [
      for (var i = 0; i < tokens.length; i++)
        Float32List.fromList(
          Float32List.sublistView(logits.floats, i * count, (i + 1) * count),
        ),
    ];
    logits.dispose();
    if (followSinger) {
      final looked = Map.fromIterables(layers, results.skip(1 + kept.length));
      attention = [
        for (final (layer, head) in size.followers)
          _attentionOf(looked[layer]!, head),
      ];
      for (final tensor in looked.values) {
        tensor.dispose();
      }
    }
    return odds;
  }

  /// For each of [WhisperSize.followers], where every token of the last [read]
  /// was looked for: one row per token, one number per [step].
  List<Float32List> attention = const [];

  static Float32List _attentionOf(OnnxTensor layer, int head) {
    final [_, _, tokens, steps] = layer.shape;
    final size = tokens * steps;
    return Float32List.fromList(
      Float32List.sublistView(layer.floats, head * size, (head + 1) * size),
    );
  }

  void dispose() {
    for (final tensor in _past.values) {
      tensor.dispose();
    }
    _past.clear();
  }
}
