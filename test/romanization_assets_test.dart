// Les dictionnaires tels que l'application les charge, licences comprises.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/reading_licenses.dart';
import 'package:musync/features/lyrics/romanization/romanization_provider.dart';
import 'package:musync/features/lyrics/romanization/romanizer.dart';

void main() {
  testWidgets('chaque écriture trouve son dictionnaire', (tester) async {
    await tester.runAsync(() async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      Future<String> read(ReadingTable table, String text) async =>
          (await container.read(romanizerProvider(table).future)).text(text);

      expect(await read(ReadingTable.japanese, '今日は'), 'kyō wa');
      expect(await read(ReadingTable.chinese, '银行'), 'yín háng');
      expect(await read(ReadingTable.none, '사랑'), 'sarang');
    });
  });

  testWidgets('leurs licences sont avec celles des bibliothèques', (
    tester,
  ) async {
    registerReadingLicenses();
    final entries = await tester.runAsync(
      () => LicenseRegistry.licenses
          .where((it) => it.packages.any({'ipadic', 'pypinyin'}.contains))
          .toList(),
    );
    expect(entries, hasLength(2));
    final texts = [
      for (final entry in entries!)
        entry.paragraphs.map((it) => it.text).join(' '),
    ];
    expect(texts.first, contains('Nara Institute of Science and Technology'));
    expect(texts.last, contains('mozillazg'));
  });
}
