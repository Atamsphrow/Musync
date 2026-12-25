/// PC : les pannes du karaoké, dites à l'utilisateur.
library;

import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_work.dart';

const String _seeLog = 'Les détails sont dans le Journal.';

/// Why [task] was not done, for the user. [memory]: what it takes, in
/// gigabytes.
String explainFailure(
  WorkFailure cause,
  KaraokeTask task, {
  required String memory,
}) => switch ((task, cause)) {
  (_, .model) => 'Le modèle n’a pas pu être ouvert.',
  (_, .memory) =>
    'Il n’y a pas assez de mémoire libre ($memory Go). Fermez d’autres '
        'programmes, puis réessayez.',
  (.voice, .song) => 'Ce morceau n’a pas pu être lu.',
  (.voice, .disk) =>
    'L’instrumental n’a pas pu être écrit. Vérifiez la place qui reste sur '
        'le disque.',
  (.lyrics, .song || .disk) =>
    'La voix de ce morceau n’a pas pu être relue. $_seeLog',
  (_, .silence) =>
    'Aucune parole n’a été entendue : personne ne chante, ou rien qui se '
        'comprenne.',
  (_, .language) =>
    'La langue de ce morceau n’a pas été reconnue. Cherchez son texte en '
        'ligne : Musync saura le caler sur la voix.',
  (_, .stuck || .other) => 'Le calcul s’est arrêté. $_seeLog',
};

/// The model was damaged, or is gone.
const String modelToDownloadAgain =
    'Le modèle est abîmé ou n’est plus là. Réessayez : il sera téléchargé à '
    'nouveau.';
