/// PC : le nom des fichiers que le karaoké garde pour chaque morceau.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:musync/features/library/data/models/song.dart';

/// What the files kept for [song] are called. Its length is part of it:
/// another recording under the same path is another song.
String karaokeNameOf(Song song) =>
    '${karaokePrefixOf(song.filePath)}-${(song.duration / 1000).round()}';

/// How the names of all that is kept for the song at [path] begin.
String karaokePrefixOf(String path) =>
    sha256.convert(utf8.encode(plainPath(path))).toString().substring(0, 32);

/// [path] written the one way it can be: Windows takes both slashes.
String plainPath(String path) =>
    Platform.isWindows ? path.replaceAll('/', r'\') : path;
