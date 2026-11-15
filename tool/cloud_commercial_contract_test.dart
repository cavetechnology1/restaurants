import 'dart:async';
import 'dart:convert';

import 'dart:io';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';

int checks = 0;
void check(bool ok) {
  checks++;
  if (!ok) throw StateError('check failed');
}

Future<void> rejects(Future<void> Function() f) async {
  bool rejected = false;
  try {
    await f();
  } catch (_) {
    rejected = true;
  }
  check(rejected);
}

class Fake implements CloudStatusTransport {
  int calls = 0;
  Map<String, Object?> value;
  Completer<void>? barrier;
  Fake(this.value);
  @override
  Future<Map<String, Object?>> read(CloudProductBinding q) async {
    calls++;
    await barrier?.future;
    return value;
  }
}

Future<void> main() async {
  const product = 'restaurants';
  final q = CloudProductBinding(
    subscription: 'sub',
    organization: 'org',
    product: product,
    instance: 'till',
  );
  final now = DateTime.fromMillisecondsSinceEpoch(1000000, isUtc: true);
  Map<String, Object?> fixture() => {
    'schemaVersion': 1,
    'product': product,
    'organization': 'org',
    'instance': 'till',
    'revision': 1,
    'offlineCore': true,
    'features': ['reports'],
    'reason': 'active',
    'evaluatedAt': 1000000,
    'paidUntil': 2000000,
    'proof': 'unsigned-online-snapshot',
  };
  final exported =
      jsonDecode(
            File.fromUri(
              Platform.script.resolve('cloud_product_access_fixture.json'),
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  check(
    CloudCommercialStatus.parse(exported, q, now).features.single == 'reports',
  );
  final transport = Fake(fixture());
  check(
    await CloudCommercialStatusClient(
          product: product,
          transport: transport,
        ).read(q) ==
        null,
  );
  check(transport.calls == 0);
  final client = CloudCommercialStatusClient(
    product: product,
    transport: transport,
    enabled: true,
    clock: () => now,
  );
  final status = (await client.read(q))!;
  check(status.features.single == 'reports' && status.offlineCoreAvailable);
  await rejects(() async {
    status.features.add('forged');
  });
  for (final patch in <Map<String, Object?>>[
    {'product': 'other'},
    {'organization': 'other'},
    {'instance': 'other'},
    {'schemaVersion': 2},
    {'proof': 'signed-license'},
    {'offlineCore': false},
    {'revision': -1},
    {'evaluatedAt': 1000001},
    {'evaluatedAt': 1},
    {'paidUntil': 1000000},
    {'paidUntil': null},
    {'reason': 'active-fake'},
    {
      'features': ['reports', 'reports'],
    },
    {
      'features': [4],
    },
    {
      'features': [''],
    },
    {'unexpected': true},
    {'reason': 'canceled'},
    {'evaluatedAt': 1.2},
  ]) {
    transport.value = {...fixture(), ...patch};
    await rejects(() async {
      await client.read(q);
    });
  }
  transport.value = {
    ...fixture(),
    'reason': 'expired',
    'features': <String>[],
    'paidUntil': 1,
  };
  check((await client.read(q))!.offlineCoreAvailable);
  transport.value = fixture();
  transport.barrier = Completer<void>();
  final pending = client.read(q);
  client.invalidateSession();
  transport.barrier!.complete();
  await rejects(() async {
    await pending;
  });
  await rejects(() async {
    await client.read(
      CloudProductBinding(
        subscription: 'sub',
        organization: 'org',
        product: 'other',
        instance: 'till',
      ),
    );
  });
  await rejects(() async {
    await CloudCommercialStatusClient(product: product, enabled: true).read(q);
  });
  transport.barrier = Completer<void>();
  final older = client.read(q);
  final newer = client.read(q);
  transport.barrier!.complete();
  await rejects(() async {
    await older;
  });
  check((await newer)!.reason == 'active');
  transport.barrier = Completer<void>();
  await rejects(() async {
    await CloudCommercialStatusClient(
      product: product,
      transport: transport,
      enabled: true,
      timeout: const Duration(milliseconds: 1),
      clock: () => now,
    ).read(q);
  });
  transport.barrier!.complete();
  stdout.writeln(
    'Cloud $product contract: $checks checks passed (fake-only, no network)',
  );
}
