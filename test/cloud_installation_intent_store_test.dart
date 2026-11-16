import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_installation_intent_store.dart';

void main() {
  late Directory dir;
  late File file;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fake-cloud-intent-');
    file = File('${dir.path}/intent.json');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test(
    'competing rotations from one snapshot have exactly one winner',
    () async {
      final first = await FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('fictional-org');
      final results = await Future.wait(
        List.generate(
          5,
          (_) => FileCloudInstallationIntentStore(file, product: 'pos')
              .rotateCanceledRequest(first.binding)
              .then<Object>((v) => v, onError: (Object error) => error),
        ),
      );
      final winners = results.whereType<CloudInstallationIntent>().toList();
      expect(winners.length, 1);
      final durable = await FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('fictional-org');
      expect(durable.binding.subscription, winners.single.binding.subscription);
    },
  );
  test('a dangling pending symlink cannot be overwritten', () async {
    await Link('${file.path}.pending').create('${dir.path}/outside');
    await expectLater(
      FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('fictional-org'),
      throwsStateError,
    );
    expect(await File('${dir.path}/outside').exists(), false);
  });
  test('fresh request rotation is scoped CAS and survives reopening', () async {
    final store = FileCloudInstallationIntentStore(file, product: 'pos');
    final first = await store.prepare('fictional-org');
    final rotated = await store.rotateCanceledRequest(first.binding);
    expect(rotated.binding.subscription, isNot(first.binding.subscription));
    expect(rotated.binding.instance, first.binding.instance);
    expect(rotated.binding.organization, first.binding.organization);
    expect(rotated.key, first.key);
    final reopened = await FileCloudInstallationIntentStore(
      file,
      product: 'pos',
    ).prepare('fictional-org');
    expect(reopened.binding.subscription, rotated.binding.subscription);
    await expectLater(
      store.rotateCanceledRequest(first.binding),
      throwsStateError,
    );
    expect(
      (await store.prepare('fictional-org')).binding.subscription,
      rotated.binding.subscription,
    );
  });
  test(
    'new organization exact name is retained across restart and changed name fails',
    () async {
      final first = await FileCloudOrganizationIntentStore(
        file,
        product: 'pos',
      ).prepare('Fictional business');
      final next = await FileCloudOrganizationIntentStore(
        file,
        product: 'pos',
      ).prepare('Fictional business');
      expect(next.organization, first.organization);
      expect(next.key, first.key);
      await expectLater(
        FileCloudOrganizationIntentStore(
          file,
          product: 'pos',
        ).prepare('Other name'),
        throwsStateError,
      );
    },
  );
  test('restart preserves intent without network or authentication', () async {
    final first = await FileCloudInstallationIntentStore(
      file,
      product: 'pos',
    ).prepare('fictional-org');
    final next = await FileCloudInstallationIntentStore(
      file,
      product: 'pos',
    ).prepare('fictional-org');
    expect(next.binding.toQuery(), first.binding.toQuery());
    expect(next.key, first.key);
    final stored = await file.readAsString();
    expect(stored.contains('token'), false);
  });
  test('overlapping calls on one store reuse the exact intent', () async {
    final store = FileCloudInstallationIntentStore(
      file,
      product: 'restaurants',
    );
    final results = await Future.wait(
      List.generate(5, (_) => store.prepare('fictional-org')),
    );
    expect(results.map((r) => r.key).toSet().length, 1);
  });
  test(
    'concurrent separate store instances retain one canonical intent',
    () async {
      for (var round = 0; round < 10; round++) {
        final results = await Future.wait(
          List.generate(
            8,
            (_) => FileCloudInstallationIntentStore(
              file,
              product: 'pos',
            ).prepare('fictional-org'),
          ),
        );
        expect(results.map((r) => r.key).toSet().length, 1);
        final durable = await FileCloudInstallationIntentStore(
          file,
          product: 'pos',
        ).prepare('fictional-org');
        expect(durable.key, results.first.key);
      }
    },
  );
  test(
    'different organization or product cannot replace an uncertain intent',
    () async {
      await FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('fictional-org');
      final before = await file.readAsString();
      await expectLater(
        FileCloudInstallationIntentStore(file, product: 'pos').prepare('other'),
        throwsStateError,
      );
      await expectLater(
        FileCloudInstallationIntentStore(
          file,
          product: 'restaurants',
        ).prepare('fictional-org'),
        throwsStateError,
      );
      expect(await file.readAsString(), before);
    },
  );
  test('corrupt or surviving partial state never regenerates keys', () async {
    await file.writeAsString('{broken');
    await expectLater(
      FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('fictional-org'),
      throwsFormatException,
    );
    await file.delete();
    await File('${file.path}.pending').writeAsString('partial');
    await expectLater(
      FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('fictional-org'),
      throwsStateError,
    );
    expect(await file.exists(), false);
  });
  test('invalid input has no local side effects', () async {
    await expectLater(
      FileCloudInstallationIntentStore(
        file,
        product: 'pos',
      ).prepare('constructor'),
      throwsStateError,
    );
    expect(await dir.list().toList(), isEmpty);
  });
}
