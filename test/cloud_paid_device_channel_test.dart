import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fixture/paid-device');
  late Fixture f;
  final calls = <MethodCall>[];
  setUp(() async {
    f = Fixture();
    await f.init();
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  test(
    'unsupported platform and construction perform zero native calls',
    () async {
      final store = MethodChannelCloudPaidDeviceStore(
        product: 'restaurants',
        channel: channel,
        supported: false,
      );
      expect(calls, isEmpty);
      await expectLater(store.read(f.scope), throwsUnsupportedError);
      await expectLater(store.clock(), throwsUnsupportedError);
      expect(calls, isEmpty);
    },
  );
  test(
    'CAS carries exact root epoch and scope version without SQLite data',
    () async {
      final store = MethodChannelCloudPaidDeviceStore(
            product: 'restaurants',
            channel: channel,
            supported: true,
          ),
          record = CloudPaidDeviceRecord(
            scope: f.scope,
            version: 7,
            epoch: 12,
            publicKey: f.public,
            state: null,
          );
      expect(
        await store.compareAndSwap(record, {'fixtureOnly': true}, select: true),
        isTrue,
      );
      expect(calls.single.method, 'compareAndSwap');
      expect(calls.single.arguments, {
        'scope': f.scope.toJson(),
        'expectedVersion': 7,
        'expectedEpoch': 12,
        'state': {'fixtureOnly': true},
        'select': true,
      });
    },
  );
  test(
    'foreign product and arbitrary signing messages never reach custody',
    () async {
      final store = MethodChannelCloudPaidDeviceStore(
            product: 'restaurants',
            channel: channel,
            supported: true,
          ),
          foreign = CloudPaidScope(
            targetBinding: f.scope.targetBinding,
            organization: 'org',
            product: 'pos',
            instance: 'installation',
          );
      await expectLater(store.read(foreign), throwsFormatException);
      await expectLater(store.sign(f.scope, [1, 2, 3]), throwsFormatException);
      expect(calls, isEmpty);
    },
  );
  test('malformed copied native public key or missing root epoch rejects', () {
    final raw = {
      'scope': f.scope.toJson(),
      'version': 0,
      'epoch': 1,
      'device': f.public.device,
      'publicKey': f.public.jwk,
      'state': null,
      'attempt': null,
      'receipt': null,
    };
    expect(CloudPaidDeviceRecord.parse(raw).device, f.public.device);
    expect(
      () => CloudPaidDeviceRecord.parse({...raw}..remove('epoch')),
      throwsFormatException,
    );
    expect(
      () => CloudPaidDeviceRecord.parse({
        ...raw,
        'device': paidEncode(List.filled(32, 0)),
      }),
      throwsFormatException,
    );
  });
  test(
    'terminal resolution carries exact saved actor intent and root epoch, rejecting forged closure before channel',
    () async {
      final store = MethodChannelCloudPaidDeviceStore(
        product: 'restaurants',
        channel: channel,
        supported: true,
      );
      final intent = {
        'actor': 'accounts:owner',
        'operation': 'license.issue',
        'request': 'saved',
        'device': f.public.device,
        'order': 'paidOrder',
        'expectedRevision': 0,
      };
      final wire = {...intent}..remove('actor');
      final resolution = {
        'schema': 1,
        'targetBinding': f.scope.targetBinding,
        'request': 'saved',
        'device': f.public.device,
        'intentDigest': paidHash(
          paidCanonicalJson({
            'actor': 'accounts:owner',
            ...f.scope.toJson(),
            'intent': wire,
          }),
        ),
        'status': 'closed_without_commit',
        'response': null,
        'closedAt': 10000,
      };
      final record = CloudPaidDeviceRecord(
        scope: f.scope,
        version: 7,
        epoch: 12,
        publicKey: f.public,
        state: null,
        attempt: intent,
      );
      await expectLater(
        store.finishResolution(record, intent, {
          ...resolution,
          'intentDigest': 'f' * 64,
        }),
        throwsFormatException,
      );
      expect(calls, isEmpty);
      expect(await store.finishResolution(record, intent, resolution), isTrue);
      expect(calls.single.method, 'finishResolution');
      expect(calls.single.arguments, {
        'scope': f.scope.toJson(),
        'expectedVersion': 7,
        'expectedEpoch': 12,
        'intent': intent,
        'resolution': resolution,
      });
    },
  );
}
