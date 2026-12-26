/// PC : « Enregistrer l'instrumental », sous les paroles.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:path/path.dart' as p;

import 'desktop_shell_harness.dart';

class _Karaoke extends KaraokeNotifier {
  _Karaoke(this._shown);

  final KaraokeState _shown;

  @override
  KaraokeState build() => _shown;
}

/// Saves in [folder], or answers as the user or the disk would.
class _SaveDialog extends FilePickerPlatform {
  _SaveDialog(this.folder);

  final Directory folder;
  bool isCancelled = false;
  Exception? failure;
  final List<String> proposed = [];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    proposed.add(fileName);
    if (failure case final failure?) throw failure;
    if (isCancelled) return null;
    final file = File(p.join(folder.path, fileName))..writeAsBytesSync(bytes);
    return Uri.file(file.path);
  }
}

void main() {
  const done = KaraokeState(isOn: true, isVoiceGone: true);
  late Directory folder;
  late _SaveDialog dialog;
  late FilePickerPlatform before;
  late Song song;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('instrumental');
    before = FilePickerPlatform.instance;
    FilePickerPlatform.instance = dialog = _SaveDialog(folder);
    song = demoSongs().first;
  });
  tearDown(() {
    FilePickerPlatform.instance = before;
    folder.deleteSync(recursive: true);
  });

  Finder button() => find.widgetWithIcon(IconButton, Icons.save_alt);

  Future<void> show(WidgetTester tester, KaraokeState state) async {
    final cache = InstrumentalCache(
      Directory(p.join(folder.path, 'morceaux'))..createSync(),
    );
    cache.filesOf(song)
      ..instrumental.writeAsStringSync('la musique')
      ..voice.writeAsStringSync('la voix');
    await pumpDesktop(
      tester,
      overrides: [
        karaokeProvider.overrideWith(() => _Karaoke(state)),
        instrumentalCacheProvider.overrideWith((ref) async => cache),
      ],
    );
  }

  /// Presses the button, and lets the files be read.
  Future<void> save(WidgetTester tester) async {
    await tester.tap(button());
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
  }

  testWidgets('la musique seule, sous le nom du fichier', (tester) async {
    await show(tester, done);
    await save(tester);
    final name = '${p.basenameWithoutExtension(song.filePath)} (instrumental)';
    expect(dialog.proposed, ['$name.wav']);
    final saved = File(p.join(folder.path, '$name.wav'));
    expect(saved.readAsStringSync(), 'la musique');
    expect(find.text('Instrumental enregistré : ${saved.path}'), findsOne);
    await finish(tester);
  });

  testWidgets('dans la tonalité du morceau, et c’est dit', (tester) async {
    await show(tester, done);
    await tester.tap(find.byTooltip('Un demi-ton plus haut'));
    await settle(tester);
    await save(tester);
    expect(
      find.textContaining(
        'Instrumental enregistré dans la tonalité du morceau',
      ),
      findsOne,
    );
    await finish(tester);
  });

  testWidgets('annulé, rien n’est dit', (tester) async {
    await show(tester, done);
    dialog.isCancelled = true;
    await save(tester);
    expect(dialog.proposed, hasLength(1));
    expect(find.byType(SnackBar), findsNothing);
    await finish(tester);
  });

  testWidgets('disque plein : c’est dit, et noté au Journal', (tester) async {
    await show(tester, done);
    dialog.failure = const FileSystemException('disque plein');
    await save(tester);
    expect(find.textContaining('n’a pas pu être enregistré'), findsOne);
    expect(
      DebugLog.instance.entries.map((entry) => entry.details),
      contains(contains('disque plein')),
    );
    await finish(tester);
  });

  testWidgets('pas avant la dernière note', (tester) async {
    await show(
      tester,
      const KaraokeState(isOn: true, isVoiceGone: true, progress: 0.6),
    );
    expect(tester.widget<IconButton>(button()).onPressed, isNull);
    await finish(tester);
  });
}
