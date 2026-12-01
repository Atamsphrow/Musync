/// Quand une recherche de paroles ne donne rien de sûr, l'IA propose
/// d'autres façons de la poser : titre sans « feat. » ni « remix »,
/// orthographe officielle, artiste en alphabet latin ou d'origine…
///
/// Une seule ronde, au plus [kMaxReworded] requêtes : chaque modèle de la
/// cascade peut prendre 25 s, et l'utilisateur attend dans le chat.
library;

import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/lyrics/data/ai_filename_reader.dart';
import 'package:musync/features/lyrics/data/lyrics_query_resolver.dart';
import 'package:musync/features/settings/data/ai_provider_config.dart';

/// Au plus autant de requêtes reformulées.
const int kMaxReworded = 3;

/// Au-delà, un « titre » n'en est pas un : réponse écartée.
const int _maxFieldLength = 120;

/// L'instruction propre à cet usage — pas celle, réglable, de la lecture
/// des noms de fichier. « JSON » y figure : certains fournisseurs
/// compatibles OpenAI refusent le mode JSON sans ce mot dans le prompt.
const String kLyricsRewordInstruction =
    'Tu aides à trouver les paroles d\'une chanson dans des bases de '
    'paroles (LRCLIB, Genius, NetEase, KuGou). Une recherche par titre et '
    'artiste n\'a rien donné de sûr. On te donne le nom du fichier, ses '
    'tags, sa durée et les recherches déjà faites. Propose au plus 3 '
    'AUTRES recherches plus susceptibles d\'aboutir : titre officiel sans '
    '« feat. », « remix », « live », « audio », numéro de piste ni '
    'parenthèses superflues ; artiste principal seul ; orthographe '
    'officielle ; titre ou artiste dans son alphabet d\'origine ou en '
    'alphabet latin ; titre original pour une reprise ou une traduction. '
    'N\'invente pas une chanson : si tu ne sais pas, renvoie une liste '
    'vide. Réponds uniquement en JSON : '
    '{"queries": [{"title": "...", "artist": "..."}]}';

/// Ce qu'on envoie au modèle : tout ce que Musync sait du morceau.
String lyricsRewordMessage(Song song, List<LyricsQuery> tried) {
  final fileName = song.filePath.split(RegExp(r'[\\/]')).last;
  final seconds = (song.duration / 1000).round();
  return [
    'Fichier : $fileName',
    'Tags : titre « ${song.title} », artiste « ${song.artist} », '
        'album « ${song.album} »',
    if (seconds > 0) 'Durée : ${seconds ~/ 60} min ${seconds % 60} s',
    'Déjà cherché :',
    for (final q in tried) '- « ${q.title} » — ${q.artist}',
  ].join('\n');
}

/// Les requêtes lisibles dans la réponse [answer] : titre non vide,
/// champs de longueur raisonnable, aucune déjà tentée, au plus
/// [kMaxReworded].
List<LyricsQuery> parseRewordedQueries(
  Map<Object?, Object?> answer,
  List<LyricsQuery> tried,
) {
  final raw = answer['queries'];
  if (raw is! List) return const [];
  final out = <LyricsQuery>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final title = '${item['title'] ?? ''}'.trim();
    final artist = '${item['artist'] ?? ''}'.trim();
    if (title.isEmpty ||
        title.length > _maxFieldLength ||
        artist.length > _maxFieldLength) {
      continue;
    }
    final query = LyricsQuery(
      title: title,
      artist: artist,
      origin: LyricsQueryOrigin.ai,
    );
    if (tried.any(query.sameAs) || out.any(query.sameAs)) continue;
    out.add(query);
    if (out.length == kMaxReworded) break;
  }
  return out;
}

/// Demande aux modèles configurés, dans l'ordre, jusqu'au premier qui
/// répond. Ne jette jamais : une panne rend une liste vide, et la
/// recherche garde son premier résultat.
class AiLyricsReformulator {
  final AiFilenameReader reader;

  const AiLyricsReformulator(this.reader);

  Future<List<LyricsQuery>> reword({
    required AiSettings settings,
    required Song song,
    required List<LyricsQuery> tried,
  }) async {
    final message = lyricsRewordMessage(song, tried);
    for (final provider in settings.usable) {
      try {
        final answer = await reader.askJson(
          provider: provider,
          instruction: kLyricsRewordInstruction,
          message: message,
        );
        final queries = parseRewordedQueries(answer, tried);
        DebugLog.instance.info(
          'IA',
          '${provider.name} propose ${queries.length} autre(s) recherche(s) '
              'de paroles',
        );
        return queries;
      } on AiReaderException catch (e) {
        DebugLog.instance.info(
          'IA',
          'Reformulation : ${provider.name} a échoué — ${e.detail}',
        );
      } on Exception catch (e) {
        DebugLog.instance.info(
          'IA',
          'Reformulation : ${provider.name} a échoué — $e',
        );
      }
    }
    return const [];
  }
}
