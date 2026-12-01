// Un fichier de données illisible est mis de côté (.corrupt) avant que le
// store, reparti à vide, ne l'écrase à sa prochaine sauvegarde.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/utils/unreadable_file.dart';
import 'package:musync/features/ai_assistant/data/automation_store.dart';
import 'package:musync/features/library/data/listening_history_store.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musync_corrupt'));
  tearDown(() => dir.deleteSync(recursive: true));

  File at(String name) => File('${dir.path}/$name');

  final words = SyncedLyrics([
    const LyricLine(
      timestamp: Duration(seconds: 1),
      text: 'mot',
      words: [
        LyricWord(
          start: Duration(seconds: 1),
          duration: Duration(milliseconds: 100),
          text: 'mot',
        ),
      ],
    ),
  ]);

  test('mots : illisible → mis de côté, puis la sauvegarde ne le touche pas',
      () async {
    final file = at(LyricsWordTimingsStore.fileName);
    file.writeAsStringSync('{ tronqué');
    final store = LyricsWordTimingsStore(root: dir);
    await store.saveWords('/m/a.mp3', words);
    await store.save();

    final aside = at('${LyricsWordTimingsStore.fileName}.corrupt');
    expect(aside.readAsStringSync(), '{ tronqué');
    expect(file.readAsStringSync(), contains('/m/a.mp3'));
  });

  test('une seconde copie illisible ne remplace pas la première', () async {
    final file = at(LyricsWordTimingsStore.fileName);
    at('${LyricsWordTimingsStore.fileName}.corrupt').writeAsStringSync('v1');
    file.writeAsStringSync('v2 illisible');
    await LyricsWordTimingsStore(root: dir).attachWords('/m/a.mp3', words);

    expect(at('${LyricsWordTimingsStore.fileName}.corrupt').readAsStringSync(),
        'v1');
    final copies = dir
        .listSync()
        .where((e) => e.path.endsWith('.corrupt'))
        .length;
    expect(copies, 2);
  });

  test('absent ou valide : aucune copie .corrupt', () async {
    final store = LyricsWordTimingsStore(root: dir);
    await store.saveWords('/m/a.mp3', words);
    await store.save();
    await LyricsWordTimingsStore(root: dir).attachWords('/m/a.mp3', words);
    expect(dir.listSync().where((e) => e.path.endsWith('.corrupt')), isEmpty);
  });

  test('historique et automatisations : même règle', () async {
    final history = at('listening_history.json')..writeAsStringSync('[1, 2]');
    expect(await ListeningHistoryStore(root: dir).load(), isEmpty);
    expect(at('listening_history.json.corrupt').readAsStringSync(), '[1, 2]');
    expect(history.existsSync(), isFalse);

    final auto = at('automations.json')..writeAsStringSync('pas du json');
    final store = AutomationStore(fileLocator: () async => auto);
    expect((await store.load()).actions, isEmpty);
    expect(at('automations.json.corrupt').readAsStringSync(), 'pas du json');
  });

  test('illisible à la LECTURE : laissé en place, mais jamais réécrit',
      () async {
    final file = at('lu.json')..writeAsStringSync('intact');
    await setAsideUnreadable(
      file,
      'Test',
      FileSystemException('E/S', file.path),
    );
    expect(file.readAsStringSync(), 'intact');
    expect(at('lu.json.corrupt').existsSync(), isFalse);
    await expectLater(
      AtomicFile.writeString(file, 'vide'),
      throwsA(isA<FileSystemException>()),
    );
    expect(file.readAsStringSync(), 'intact');
  });
}
