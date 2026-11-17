import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_enrollment_attempt_store.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_commercial_status.dart';

void main() {
  for (final product in ['pos', 'restaurants']) {
    test(
      '$product persists exact generation across restart, conflict and concurrent attempts',
      () async {
        final dir = await Directory.systemTemp.createTemp('cloud-attempt-');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/attempt.json');
        final b = CloudProductBinding(
          organization: 'org',
          product: product,
          instance: 'device',
          subscription: 'attempt',
        );
        var loads = 0;
        Future<int> load() async {
          loads++;
          return 3;
        }

        final results = await Future.wait([
          FileCloudEnrollmentAttemptStore(file).prepare(b, 'basic', 1, load),
          FileCloudEnrollmentAttemptStore(file).prepare(b, 'basic', 1, load),
        ]);
        expect(results, [3, 3]);
        expect(loads, 1);
        expect(
          await FileCloudEnrollmentAttemptStore(
            file,
          ).prepare(b, 'basic', 1, () async => 99),
          3,
        );
        await expectLater(
          FileCloudEnrollmentAttemptStore(file).prepare(b, 'other', 1, load),
          throwsStateError,
        );
        expect(loads, 1);
        await file.writeAsString('null');
        await expectLater(
          FileCloudEnrollmentAttemptStore(file).prepare(b, 'basic', 1, load),
          throwsStateError,
        );
        expect(loads, 1);
      },
    );
  }
  test(
    'surviving pending file blocks generation refresh and no accept is possible',
    () async {
      final dir = await Directory.systemTemp.createTemp('cloud-attempt-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/attempt.json');
      await File('${file.path}.pending').writeAsString('{}');
      var loaded = false;
      await expectLater(
        FileCloudEnrollmentAttemptStore(file).prepare(
          CloudProductBinding(
            organization: 'org',
            product: 'pos',
            instance: 'device',
            subscription: 'attempt',
          ),
          'basic',
          1,
          () async {
            loaded = true;
            return 0;
          },
        ),
        throwsStateError,
      );
      expect(loaded, false);
      expect(await file.exists(), false);
    },
  );
}
