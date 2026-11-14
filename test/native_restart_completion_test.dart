import 'package:flutter_test/flutter_test.dart';
import '../integration_test/ingredient_journal_native_restart_test.dart';

void main() {
  test(
    'forced teardown failure never publishes done despite framework pass',
    () {
      final gate = NativeRestartCompletion();
      var writes = 0;
      expect(
        () =>
            gate.checkGuards(() => throw StateError('forced teardown failure')),
        throwsStateError,
      );
      expect(gate.publish(true, true, () => writes++), false);
      expect(writes, 0);
      expect(gate.guardsCompleted, false);
      expect(gate.failed, true);
    },
  );
  test(
    'missing guards or evidence never publish; successful guarded run does',
    () {
      final gate = NativeRestartCompletion();
      var writes = 0;
      expect(gate.publish(true, true, () => writes++), false);
      gate.checkGuards(() {});
      expect(gate.publish(true, false, () => writes++), false);
      expect(gate.publish(false, true, () => writes++), false);
      expect(gate.publish(true, true, () => writes++), true);
      expect(writes, 1);
    },
  );
}
