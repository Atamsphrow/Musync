/// Musync sur ordinateur (Windows ; Linux sert aux essais).
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Forces [isDesktop] in a test, which otherwise always runs as the phone
/// app — the machine running the tests is itself a desktop.
@visibleForTesting
bool? debugIsDesktopOverride;

final bool _hostIsDesktop =
    (Platform.isWindows || Platform.isLinux) &&
    !Platform.environment.containsKey('FLUTTER_TEST');

/// Whether this is the desktop app: no MediaStore, no media notification, no
/// floating bubble, no lock screen.
bool get isDesktop => debugIsDesktopOverride ?? _hostIsDesktop;

/// The serif of the « stylised » lyrics. Windows has no family called
/// « serif », and would quietly fall back to its plain font.
final String serifFontFamily = Platform.isWindows ? 'Georgia' : 'serif';

/// Where Musync keeps the files the phone app puts in its private documents
/// directory. On a PC that directory is the user's own « Documents » folder,
/// so they go with the rest of the app's data instead.
Future<Directory> appDocumentsDirectory() => isDesktop
    ? getApplicationSupportDirectory()
    : getApplicationDocumentsDirectory();
