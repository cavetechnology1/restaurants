import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/cloud_paid_lease_v3.dart';
import 'package:cave_restaurants/core/services/cloud_paid_device_store.dart';
import 'package:cave_restaurants/core/services/cloud_paid_authority.dart';
import 'fixtures/cloud_paid_native_fixture.dart';

void main() {
  late Fixture f;
  setUp(() async {
    f = Fixture();
    await f.init();
  });
  test(
    'actual Cloud retained-receipt fixture uses identical v3 proof/lease/anchor bytes',
    () async {
      final raw =
          jsonDecode(
                await File(
                  'test/fixtures/cloud-paid-v3-restaurants.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      expect(raw['fixtureOnly'], true);
      final trust = CloudPaidTrust.parse(raw['trust']),
          scope = CloudPaidScope.parse({
            ...raw['scope'] as Map,
            'targetBinding': (raw['trust'] as Map)['targetBinding'],
          }),
          key = CloudPaidDevicePublicKey(raw['publicKey']);
      expect(key.device, raw['device']);
      final challenge = CloudPaidChallenge.parse(
        raw['challenge'],
        trust: trust,
        scope: scope,
        actor: raw['actor'] as String,
        device: key.device,
        expectedNonce: raw['clientNonce'] as String,
        intent: Map<String, Object?>.from(raw['intent'] as Map),
      );
      final store =
          PaidFixtureStore()
            ..record = CloudPaidDeviceRecord(
              scope: scope,
              version: 0,
              publicKey: key,
              state: null,
            );
      final authority = CloudPaidAuthority(
        trust: trust,
        store: store,
        product: 'restaurants',
      );
      expect(
        await authority.acceptDelivery(
          scope: scope,
          challenge: challenge,
          started: store.sample,
          delivery: raw['delivery'],
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(await authority.allowsEmployeeAddition(2), isTrue);
      expect(await authority.allowsEmployeeAddition(3), isFalse);
      final status = await authority.inspect();
      expect(status.state, CloudPaidAccessState.active);
      expect(status.effectiveTotal, 3);
      expect(status.fullOffline, isFalse);
      expect(await authority.allowsFullOffline(), isFalse);
    },
  );
  test(
    'free owner plus one employee and disabled authority perform no native IO',
    () async {
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
      expect(f.store.calls, 0);
      final disabled = CloudPaidAuthority.disabled();
      expect(await disabled.allowsEmployeeAddition(0), isTrue);
      expect(await disabled.allowsEmployeeAddition(1), isFalse);
      expect(await disabled.allowsEmployeeAddition(-1), isFalse);
      expect(f.store.calls, 0);
    },
  );
  test(
    'no state, cached signature alone and unsigned status cannot provision',
    () async {
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      f.store.selected = f.scope.key;
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(
        await f.accept({
          'schema': 1,
          'targetBinding': f.scope.targetBinding,
          'issuance': 'issuance',
          'envelope': await f.signed(f.payload()),
          'timeAnchor': {'status': 'active'},
        }),
        isFalse,
      );
      expect(f.store.record!.version, 0);
    },
  );
  test(
    'fresh signed lease and nonce anchor permit finite TOTAL not additive seats',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      expect(await f.authority.allowsEmployeeAddition(1), isTrue);
      expect(await f.authority.allowsEmployeeAddition(2), isFalse);
      expect(await f.authority.allowsEmployeeAddition(3), isFalse);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'signed full offline is freshly checked with no sync authority',
    () async {
      final payload = f.payload()..['features'] = [cloudFullOfflineCapability];
      expect(await f.accept(await f.delivery(leasePayload: payload)), isTrue);
      expect((await f.authority.inspect()).fullOffline, isTrue);
      expect(await f.authority.allowsFullOffline(), isTrue);
      expect(await f.authority.allowsEmployeeAddition(2), isFalse);

      f.store.failCas = true;
      expect(await f.authority.allowsFullOffline(), isFalse);
      f.store.failCas = false;
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 20100);
      expect(await f.authority.allowsFullOffline(), isFalse);
      expect((await f.authority.inspect()).fullOffline, isFalse);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test('unknown, reserved and duplicated signed capabilities reject', () async {
    for (final features in [
      ['online_sync'],
      [cloudFullOfflineCapability, 'online_sync'],
      [cloudFullOfflineCapability, cloudFullOfflineCapability],
    ]) {
      final payload = f.payload()..['features'] = features;
      expect(await f.accept(await f.delivery(leasePayload: payload)), isFalse);
    }
    expect(await f.authority.allowsFullOffline(), isFalse);
  });
  test(
    'finite zero never becomes unlimited or removes permanent free allowance',
    () async {
      expect(await f.accept(await f.delivery(cashiers: 0)), isTrue);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  for (final field in [
    'targetBinding',
    'organization',
    'product',
    'instance',
    'device',
    'issuer',
    'policyRevision',
  ]) {
    test('signed foreign $field cannot grant this scope', () async {
      final p = f.payload();
      p[field] =
          field == 'policyRevision'
              ? 2
              : field == 'targetBinding'
              ? 'b' * 64
              : 'foreign';
      await expectLater(
        f.trust.lease(await f.signed(p), f.scope, f.public.device),
        throwsFormatException,
      );
    });
  }
  test(
    'v2 signature domain, unknown key, tamper and extra fields reject',
    () async {
      final v2 = await f.signed(
        f.payload(),
        domain: 'CaveCloudOfflineLicense/v2',
      );
      await expectLater(
        f.trust.lease(v2, f.scope, f.public.device),
        throwsFormatException,
      );
      await expectLater(
        f.trust.lease(
          await f.signed(f.payload(), keyId: 'unknown'),
          f.scope,
          f.public.device,
        ),
        throwsFormatException,
      );
      final e = await f.signed(f.payload());
      e['payload'] = paidEncode(
        utf8.encode(jsonEncode(f.payload(cashiers: 99))),
      );
      await expectLater(
        f.trust.lease(e, f.scope, f.public.device),
        throwsFormatException,
      );
      final p = f.payload()..['extra'] = true;
      await expectLater(
        f.trust.lease(await f.signed(p), f.scope, f.public.device),
        throwsFormatException,
      );
    },
  );
  test(
    'canonical unpadded encodings and fixed payload order required',
    () async {
      final e = await f.signed(f.payload());
      e['payload'] = '${e['payload']}=';
      await expectLater(
        f.trust.lease(e, f.scope, f.public.device),
        throwsFormatException,
      );
      final p = f.payload(),
          reversed = {for (final key in p.keys.toList().reversed) key: p[key]};
      await expectLater(
        f.trust.lease(await f.signed(reversed), f.scope, f.public.device),
        throwsFormatException,
      );
    },
  );
  for (final kind in ['null', 'unlimited', 'negative', 'feature']) {
    test(
      'unsupported $kind paid capabilities reject rather than widening',
      () async {
        final p = f.payload();
        if (kind == 'feature') {
          p['features'] = ['DESKTOP_SYNC'];
        } else {
          p['limits'] = {
            'cashiers':
                kind == 'null'
                    ? null
                    : kind == 'negative'
                    ? {'kind': 'finite', 'value': -1}
                    : {'kind': 'unlimited'},
          };
        }
        await expectLater(
          f.trust.lease(await f.signed(p), f.scope, f.public.device),
          throwsFormatException,
        );
      },
    );
  }
  test('fresh signed anchor cannot use another nonce or issuance', () async {
    expect(
      await f.accept(await f.delivery(nonce: paidEncode(List.filled(32, 4)))),
      isFalse,
    );
    expect(await f.accept(await f.delivery(issuance: 'other')), isFalse);
    expect(f.store.record!.version, 0);
  });
  test(
    'anchor must be inside captured challenge and lease, never unsigned clock',
    () async {
      for (final observed in [9999, 11000, 30000]) {
        expect(await f.accept(await f.delivery(observedAt: observed)), isFalse);
      }
      expect(f.store.record!.version, 0);
    },
  );
  test(
    'bounded same-boot roundtrip required, entire elapsed time counted',
    () async {
      final start = f.store.sample;
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 1100);
      expect(await f.accept(await f.delivery(), started: start), isFalse);
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 150);
      expect(await f.accept(await f.delivery(), started: start), isTrue);
      expect(f.store.record!.state!['serverAt'], 10060);
    },
  );
  test(
    'reboot and continuous-time discontinuity pause paid, free still usable',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      f.store.sample = CloudPaidClockSample(
        boot: '11234567-89ab-cdef-0123-456789abcdef',
        continuousMs: 100,
      );
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 99);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
    },
  );
  test(
    'immutable expiry and monotonic last seen survive authority reconstruction',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 20100);
      final reopened = CloudPaidAuthority(
        trust: f.trust,
        store: f.store,
        product: 'restaurants',
      );
      expect(await reopened.allowsEmployeeAddition(1), isFalse);
      expect(await reopened.allowsEmployeeAddition(0), isTrue);
    },
  );
  test('CAS conflict cannot grant paid quantity', () async {
    expect(await f.accept(await f.delivery()), isTrue);
    f.store.failCas = true;
    expect(await f.authority.allowsEmployeeAddition(1), isFalse);
  });
  test(
    'same revision changed payload and older revision cannot replace authority',
    () async {
      expect(await f.accept(await f.delivery(revision: 2)), isTrue);
      expect(
        await f.accept(await f.delivery(revision: 2, cashiers: 5)),
        isFalse,
      );
      expect(await f.accept(await f.delivery(revision: 1)), isFalse);
      expect(f.store.record!.state!['revision'], 2);
    },
  );
  test(
    'fresh signed denial revokes permanently for same key incarnation',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      expect(
        await f.accept(await f.delivery(revision: 2, revoked: true)),
        isTrue,
      );
      expect((await f.authority.inspect()).state, CloudPaidAccessState.revoked);
      expect(
        (await f.authority.inspect(scope: f.scope)).state,
        CloudPaidAccessState.revoked,
      );
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(await f.accept(await f.delivery(revision: 3)), isFalse);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'explicit disconnect pauses authority and stale session cannot deliver',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      await f.authority.pause();
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(
        await f.accept(await f.delivery(revision: 2), isCurrent: () => false),
        isFalse,
      );
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'pause during native CAS cannot be overwritten by an in-flight addition',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      f.store.beforeCas = () => f.authority.pause();
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(f.store.selected, isNull);
      expect(f.store.record!.state!['paused'], isTrue);
    },
  );
  test(
    'pause after native CAS but before final clock prevents a late paid result',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      var reads = 0;
      f.store.beforeClock = () async {
        if (++reads == 2) await f.authority.pause();
      };
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(f.store.selected, isNull);
    },
  );
  test(
    'disconnect during first signed delivery prevents stale selection',
    () async {
      f.store.beforeCas = () => f.authority.pause();
      expect(await f.accept(await f.delivery()), isFalse);
      expect(f.store.selected, isNull);
      expect(f.store.record!.state, isNull);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'cached older anchor cannot rewind same-boot time without an intervening paid read',
    () async {
      expect(await f.accept(await f.delivery()), isTrue);
      final staleNonce = paidEncode(List.filled(32, 9)),
          oldDelivery = await f.delivery(nonce: staleNonce, observedAt: 10020),
          oldChallenge = f.challenge(nonce: staleNonce);
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 20100);
      expect(await f.accept(oldDelivery, proof: oldChallenge), isFalse);
      expect(await f.authority.allowsEmployeeAddition(1), isFalse);
      expect(await f.authority.allowsEmployeeAddition(0), isTrue);
    },
  );
  test(
    'faster fresh redelivery preserves conservative same-boot high-water time',
    () async {
      final start = f.store.sample;
      f.store.sample = CloudPaidClockSample(boot: boot, continuousMs: 200);
      expect(await f.accept(await f.delivery(), started: start), isTrue);
      expect(f.store.record!.state!['serverAt'], 10110);
      final nonce = paidEncode(List.filled(32, 10));
      expect(
        await f.accept(
          await f.delivery(nonce: nonce, observedAt: 10020),
          proof: f.challenge(nonce: nonce),
        ),
        isTrue,
      );
      expect(f.store.record!.state!['serverAt'], 10110);
      expect((await f.authority.inspect()).validForMs, 19890);
    },
  );
}
