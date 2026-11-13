import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/table_operation_queue.dart';

void main() {
  test(
    'rapid edits serialize and flush waits until newest durable write',
    () async {
      final queue = TableOperationQueue();
      final gate = Completer<void>();
      final applied = <int>[];
      final first = queue.run('A', () async {
        await gate.future;
        applied.add(1);
      });
      final second = queue.run('A', () async {
        applied.add(2);
      });
      var mayLeave = false;
      final leave = queue.flush('A').then((_) => mayLeave = true);
      await Future<void>.delayed(Duration.zero);
      expect(mayLeave, isFalse);
      expect(applied, isEmpty);
      gate.complete();
      await Future.wait([first, second, leave]);
      expect(applied, [1, 2]);
      expect(mayLeave, isTrue);
    },
  );
  test('failed save blocks barrier; successful retry clears failure', () async {
    final queue = TableOperationQueue();
    await expectLater(
      queue.run<void>('A', () async => throw StateError('disk full')),
      throwsStateError,
    );
    await expectLater(queue.flush('A'), throwsStateError);
    await queue.run<void>('A', () async {});
    await queue.flush('A');
  });
  test(
    'settlement rotates generation before releasing late stale write',
    () async {
      final queue = TableOperationQueue();
      final gate = Completer<void>();
      var paid = false;
      var reopened = false;
      final settle = queue.run('A', () async {
        await gate.future;
        paid = true;
        queue.invalidatePendingWrites('A');
      });
      final oldEpoch = queue.epoch('A');
      final save = queue.run('A', () async {
        if (queue.epoch('A') == oldEpoch) reopened = true;
      });
      gate.complete();
      await Future.wait([settle, save]);
      expect(paid, isTrue);
      expect(reopened, isFalse);
    },
  );
  test('independent tables do not block each other', () async {
    final queue = TableOperationQueue();
    final gate = Completer<void>();
    final a = queue.run('A', () => gate.future);
    var b = false;
    await queue.run('B', () async {
      b = true;
    });
    expect(b, isTrue);
    gate.complete();
    await a;
  });
}
