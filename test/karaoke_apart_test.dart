/// PC : ce qui est gardé dans un isolat à part.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/apart.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';

/// Counts what it is asked, and cannot leave the isolate it was made in.
class _Counter {
  _Counter(this.count);

  int count;
  final Finalizer<void> _stays = Finalizer((_) {});

  int add(int value) {
    _stays.attach(this, null, detach: this);
    _stays.detach(this);
    return count += value;
  }
}

void main() {
  test('reste le même d’un appel à l’autre, dans l’ordre', () async {
    const first = 40;
    final counter = await Apart.open(() => _Counter(first));
    final answers = [
      for (var i = 0; i < 3; i++)
        counter.use((it) async {
          // Another call does not come in between.
          await Future<void>.delayed(Duration(milliseconds: 3 - i));
          return it.add(i);
        }),
    ];
    expect(await Future.wait(answers), [40, 41, 43]);
    expect(await counter.use<int?>((it) => null), isNull);
    counter.close();
  });

  test('ses erreurs arrivent à qui l’appelle, et il continue', () async {
    final counter = await Apart.open(() => _Counter(1));
    await expectLater(
      counter.use<int>((it) => throw const OnnxException('trop petit')),
      throwsA(
        isA<OnnxException>().having(
          (it) => it.message,
          'message',
          'trop petit',
        ),
      ),
    );
    expect(await counter.use((it) => it.add(1)), 2);
    counter.close();
    await expectLater(
      Apart.open<int>(() => throw const OnnxException('introuvable')),
      throwsA(isA<OnnxException>()),
    );
  });
}
