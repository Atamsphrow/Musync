/// Mettre un fichier préparé à la place d'un autre, même sous Windows quand
/// le lecteur tient ce dernier ouvert.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

/// Suffix of the original while it is set aside (see [swapInto]).
const String kSetAsideSuffix = '.musync.old';

/// Moves [ready] over [targetPath], leaving a whole file there at all times
/// it can: on failure the original is back in place and the error rethrown.
///
/// Android and Linux replace a file that is being played without a murmur.
/// Windows refuses to replace an open file but lets it be *renamed* when its
/// reader allows it, as the player does: the original steps aside, the new
/// file takes its name, and the player finishes with the old one.
///
/// [setAside] is what decides between the two, for the tests.
Future<void> swapInto(
  File ready,
  String targetPath, {
  @visibleForTesting bool? setAside,
  @visibleForTesting
  Future<void> Function(File from, String to) rename = _rename,
}) async {
  try {
    await rename(ready, targetPath);
    return;
  } on FileSystemException {
    if (!(setAside ?? Platform.isWindows)) rethrow;
    if (!await File(targetPath).exists()) rethrow;
  }
  final aside = File(
    '$targetPath.${DateTime.now().microsecondsSinceEpoch}$kSetAsideSuffix',
  );
  await patiently(() => rename(File(targetPath), aside.path));
  try {
    await patiently(() => rename(ready, targetPath));
  } catch (_) {
    await patiently(() => rename(aside, targetPath));
    rethrow;
  }
  try {
    // Windows really removes it once the player lets go of it.
    await aside.delete();
  } on FileSystemException {
    // Left behind: not an audio extension, so never shown as a track.
  }
}

Future<void> _rename(File from, String to) async => from.rename(to);

/// Runs [action] — a rename, a delete — again for a moment while Windows
/// refuses it. It does for as long as anyone reads the file: Musync's own scan
/// after a change, the antivirus. A few milliseconds, every time.
Future<T> patiently<T>(
  Future<T> Function() action, {
  @visibleForTesting bool? onWindows,
}) async {
  for (var wait = 10; ; wait *= 2) {
    try {
      return await action();
    } on FileSystemException catch (error) {
      final busy = _busyCodes.contains(error.osError?.errorCode);
      if (!(onWindows ?? Platform.isWindows) || !busy || wait > 320) rethrow;
    }
    await Future<void>.delayed(Duration(milliseconds: wait));
  }
}

/// Access denied, sharing violation, lock violation.
const Set<int> _busyCodes = {5, 32, 33};
