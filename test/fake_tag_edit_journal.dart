import 'package:musync/core/id3/tag_edit_journal.dart';

/// En mémoire : un test d'écran ne peut pas attendre de vrais fichiers.
class FakeTagEditJournal extends TagEditJournal {
  final Map<String, List<TagEdit>> batches = {};
  bool broken = false;

  TagEditBatch _of(String id) => TagEditBatch(
    id: id,
    kind: TagEditKind.values.byName(id.split('_').last),
    date: DateTime(2026),
    edits: batches[id]!,
  );

  @override
  Future<void> add(String batchId, TagEdit edit) async {
    if (broken) throw const FormatException('plein');
    batches[batchId] = [...?batches[batchId], edit];
  }

  @override
  Future<void> remove(String batchId, Set<String> paths) async {
    final rest = [
      for (final e in batches[batchId] ?? const <TagEdit>[])
        if (!paths.contains(e.filePath)) e,
    ];
    rest.isEmpty ? batches.remove(batchId) : batches[batchId] = rest;
  }

  @override
  Future<List<TagEditBatch>> list() async =>
      [for (final id in batches.keys) _of(id)];

  @override
  Future<TagEditBatch?> batch(String batchId) async =>
      batches.containsKey(batchId) ? _of(batchId) : null;
}
