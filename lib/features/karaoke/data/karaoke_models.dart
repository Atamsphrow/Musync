/// PC : les réseaux de neurones du karaoké, téléchargés à la demande.
library;

/// One file of a model, at the exact version Musync was tried with.
class ModelFile {
  const ModelFile(
    this.name, {
    required this.url,
    required this.size,
    required this.sha256,
  });

  final String name;
  final String url;

  /// In bytes.
  final int size;
  final String sha256;
}

const String _hub = 'https://huggingface.co';
const String _demucs =
    '$_hub/HRSadeghi/demucs-onnx/resolve/'
    '9128f6ee0f1b8e333b5b8d12613aefb3bebc249a';
const String _whisperSmall =
    '$_hub/onnx-community/whisper-small_timestamped/resolve/'
    '65caa70f294b46e1c33ff820aae6b16d048ab818';
const String _whisperTurbo =
    '$_hub/onnx-community/whisper-large-v3-turbo_timestamped/resolve/'
    'b3f77bf9a8c4d5ea3415827033d1ffea7955fd9a';

class KaraokeModel {
  const KaraokeModel(this.name, this.files);

  /// Demucs v4, the network fine-tuned for the voice.
  static const KaraokeModel voice = KaraokeModel('voix', [
    ModelFile(
      'demucs.onnx',
      url: '$_demucs/htdemucs_ft_3.onnx',
      size: 168683222,
      sha256:
          '31baa94de72168b84feba38dbae38c99ac6c3877c4184e5892c837a4ea76f4e5',
    ),
  ]);

  /// Whisper small.
  static const KaraokeModel lightLyrics = KaraokeModel('paroles-leger', [
    ModelFile(
      'encodeur.onnx',
      url: '$_whisperSmall/onnx/encoder_model_q4.onnx',
      size: 66178491,
      sha256:
          '433fc34451d145ff5cc3e80cfeef42f9d0d91886fdcba02ec6e70075f1d1d53f',
    ),
    ModelFile(
      'decodeur.onnx',
      url: '$_whisperSmall/onnx/decoder_model_merged_int8.onnx',
      size: 156795750,
      sha256:
          'c831996a6d5a535cf17447b0d7ecc36da6b72696e6fb906852ba6136b9199abb',
    ),
    ModelFile(
      'mots.json',
      url: '$_whisperSmall/tokenizer.json',
      size: 2480466,
      sha256:
          '27fc476bfe7f17299480be2273fc0608e4d5a99aba2ab5dec5374b4482d1a566',
    ),
  ]);

  /// Whisper large v3 turbo.
  static const KaraokeModel preciseLyrics = KaraokeModel('paroles-precis', [
    ModelFile(
      'encodeur.onnx',
      url: '$_whisperTurbo/onnx/encoder_model_q4.onnx',
      size: 425003939,
      sha256:
          '41ad35ee01012d68837d142d74de34d3bb32dc040a61817de470011219b1b1eb',
    ),
    ModelFile(
      'decodeur.onnx',
      url: '$_whisperTurbo/onnx/decoder_model_merged_q4.onnx',
      size: 334207912,
      sha256:
          '6bf129462f6bc8722726291e3fdbd8bc07000f66336b4ef1387d5d8d636f4186',
    ),
    ModelFile(
      'mots.json',
      url: '$_whisperTurbo/tokenizer.json',
      size: 2480645,
      sha256:
          'b3c8202bbf06d8ee4232c5984baa563784ac4737e2e7fdc42fa180200d3cfcdb',
    ),
  ]);

  static const List<KaraokeModel> values = [voice, lightLyrics, preciseLyrics];

  /// The name of its folder.
  final String name;
  final List<ModelFile> files;

  /// In bytes.
  int get size => files.fold(0, (sum, file) => sum + file.size);
}
