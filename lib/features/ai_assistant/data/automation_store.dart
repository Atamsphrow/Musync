/// Persistance des automatisations : actions planifiées + déclencheur écouteurs.
///
/// Un seul fichier JSON atomique (`automations.json`), même pattern que les
/// autres stores de l'app. Le côté natif (alarmes, boot) ne lit JAMAIS ce
/// fichier : Dart lui pousse un miroir via le canal `scheduler`
/// (`syncAlarms`), et ce miroir est la seule chose que le natif réarme.
library;

import 'dart:convert';
import 'dart:io';

import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/core/utils/unreadable_file.dart';
import 'package:musync/features/ai_assistant/data/automation.dart';
import 'package:path_provider/path_provider.dart';

/// L'état complet des automatisations.
class AutomationsDoc {
  final List<ScheduledAction> actions;
  final HeadphoneTrigger? headphoneTrigger;

  const AutomationsDoc({this.actions = const [], this.headphoneTrigger});

  /// Au moins une automatisation (planifiée ou déclencheur écouteurs).
  bool get hasAny => actions.isNotEmpty || headphoneTrigger != null;

  Map<String, Object?> toJson() => {
        'actions': [for (final a in actions) a.toJson()],
        if (headphoneTrigger != null) 'headphoneTrigger': headphoneTrigger!.toJson(),
      };

  static AutomationsDoc fromJson(Object? json) {
    if (json is! Map) return const AutomationsDoc();
    final rawActions = json['actions'];
    return AutomationsDoc(
      actions: [
        if (rawActions is List)
          for (final e in rawActions)
            ?ScheduledAction.fromJson(e),
      ],
      headphoneTrigger: HeadphoneTrigger.fromJson(json['headphoneTrigger']),
    );
  }
}

class AutomationStore {
  static const String _fileName = 'automations.json';

  /// Where the file lives. Production reads the app's documents directory;
  /// tests inject a temporary file instead — `path_provider` has no plugin
  /// in a unit test.
  final Future<File> Function()? fileLocator;

  const AutomationStore({this.fileLocator});

  Future<File> _file() async {
    final locator = fileLocator;
    if (locator != null) return locator();
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  /// Jamais d'exception : un fichier illisible = pas d'automatisations, et
  /// l'app continue de marcher.
  Future<AutomationsDoc> load() async {
    File? file;
    try {
      file = await _file();
      if (!await file.exists()) return const AutomationsDoc();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        // Not a document: set aside, or the next alarm saved would write
        // « one alarm » over every alarm the user had.
        await setAsideUnreadable(file, 'Automatisations');
        return const AutomationsDoc();
      }
      return AutomationsDoc.fromJson(decoded);
    } catch (error, stack) {
      DebugLog.instance.error(
        'Automatisations',
        'Automatisations illisibles : ignorées',
        error: error,
        stackTrace: stack,
      );
      if (file != null) await setAsideUnreadable(file, 'Automatisations', error);
      return const AutomationsDoc();
    }
  }

  /// Écriture atomique, sérialisée par fichier — voir [AtomicFile].
  ///
  /// L'échec est journalisé ici ET propagé : l'appelant (`_commit`) restaure
  /// l'état affiché et n'arme pas le natif quand le document n'est pas sur
  /// disque — avaler l'erreur laisserait une automatisation active en
  /// mémoire qui disparaît au redémarrage.
  Future<void> save(AutomationsDoc doc) async {
    try {
      await AtomicFile.writeString(
        await _file(),
        jsonEncode(doc.toJson()),
      );
    } catch (error, stack) {
      DebugLog.instance.error(
        'Automatisations',
        'Écriture des automatisations impossible',
        error: error,
        stackTrace: stack,
      );
      rethrow;
    }
  }
}
