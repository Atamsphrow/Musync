/// Pourquoi un morceau n'a pas pu être enregistré, en clair.
library;

import 'dart:io';

/// Turns an OS error into something the user can act on.
///
/// Every one of these is a situation only they can resolve, and the raw
/// message ("Errno = 28") tells them nothing about which. Naming the cause is
/// the difference between "the app is broken" and "the disk is full".
///
/// The same number means something else on Windows, hence [onWindows].
String describeWriteFailure(FileSystemException error, {bool? onWindows}) {
  final code = error.osError?.errorCode;
  final known = onWindows ?? Platform.isWindows
      ? _onWindows(code)
      : _onPhone(code);
  return known ??
      'Écriture impossible : ${error.osError?.message ?? error.message}';
}

const String _noRoom =
    'L’enregistrement écrit une copie temporaire du morceau avant de la '
    'substituer à l’original, il faut donc brièvement deux fois sa taille.';

const String _readOnlySupport =
    'Ce support est en lecture seule. Le fichier ne peut pas être modifié là '
    'où il se trouve.';

const String _inUse =
    'Le fichier est utilisé par une autre application. Fermez-la et '
    'réessayez.';

const String _gone =
    'Le fichier a disparu pendant l’enregistrement. Relancez l’analyse de la '
    'bibliothèque.';

String? _onPhone(int? code) => switch (code) {
  // Scoped storage's answer for a file the app can read but has no write
  // grant on — by far the most common failure here.
  13 || 1 =>
    'Écriture refusée par Android. Autorisez l’accès à tous les fichiers pour '
        'que Musync puisse modifier les tags.',
  // ENOSPC. The rewrite path needs room for a second copy of the track before
  // the rename swaps it in, so this can happen on a phone that still looks
  // like it has a little space left.
  28 => 'Espace insuffisant sur l’appareil. $_noRoom',
  // EROFS — an SD card mounted read-only, usually.
  30 => _readOnlySupport,
  // ETXTBSY / EBUSY.
  16 || 26 => _inUse,
  // ENOENT, between the existence check and the write.
  2 => _gone,
  _ => null,
};

String? _onWindows(int? code) => switch (code) {
  // ERROR_ACCESS_DENIED: the read-only box of the file, or a folder of Windows
  // or of another user.
  5 =>
    'Windows refuse l’écriture : le fichier est en lecture seule, ou dans un '
        'dossier protégé.',
  // ERROR_HANDLE_DISK_FULL / ERROR_DISK_FULL.
  39 || 112 => 'Espace insuffisant sur le disque. $_noRoom',
  // ERROR_WRITE_PROTECT.
  19 => _readOnlySupport,
  // ERROR_SHARING_VIOLATION / ERROR_LOCK_VIOLATION.
  32 || 33 => _inUse,
  // ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND.
  2 || 3 => _gone,
  _ => null,
};
