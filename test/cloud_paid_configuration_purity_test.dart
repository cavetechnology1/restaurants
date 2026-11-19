import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:cave_restaurants/core/services/cloud_paid_runtime.dart';
import 'package:cave_restaurants/core/services/cloud_paid_configuration.dart';

void main() {
  final packages =
          jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
              as Map,
      sdk = Directory.fromUri(Uri.parse(packages['flutterRoot'] as String)),
      dart = '${sdk.path}/bin/cache/dart-sdk/bin/dart';
  final closed = Map<String, String>.from(
        jsonDecode(
              File(
                'test/fixtures/cloud-lane-license-isolation-defines.json',
              ).readAsStringSync(),
            )
            as Map,
      ),
      profile = jsonDecode(closed['CAVE_NATIVE_CLOUD_PROFILE']!) as Map,
      golden =
          jsonDecode(
                File(
                  'test/fixtures/cloud-paid-v3-restaurants.json',
                ).readAsStringSync(),
              )
              as Map,
      trust = Map<String, Object?>.from(golden['trust'] as Map)
        ..['targetBinding'] = profile['targetBinding'];
  final valid = {
    ...closed,
    'CAVE_NATIVE_PAID_DELIVERY_ENABLED': 'true',
    'CAVE_NATIVE_PAID_TRUST_MANIFEST': jsonEncode(trust),
    'CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256': 'f' * 64,
  };
  final scenarios = <
    ({String name, Map<String, String> defines, bool allowed, String? marker})
  >[
    (
      name:
          'disabled pure configuration returns before parsing dormant malformed data',
      defines: {'CAVE_NATIVE_PAID_TRUST_MANIFEST': 'not-json'},
      allowed: true,
      marker: 'DISABLED_WITHOUT_IO',
    ),
    (
      name:
          'actual plain Dart validates public paid data without Flutter or device runtime',
      defines: valid,
      allowed: true,
      marker: 'PUBLIC_CONFIGURATION_ONLY',
    ),
    (
      name: 'requested paid data rejects missing native Cloud opt-in',
      defines: {...valid, 'CAVE_NATIVE_CLOUD_SETUP_ENABLED': 'false'},
      allowed: false,
      marker: null,
    ),
    (
      name: 'requested paid data rejects missing separate evidence',
      defines: {
        ...valid,
        'CAVE_RESTAURANTS_PAID_DELIVERY_ACCEPTANCE_SHA256': '',
      },
      allowed: false,
      marker: null,
    ),
    (
      name: 'requested public data rejects foreign signed target',
      defines: {
        ...valid,
        'CAVE_NATIVE_PAID_TRUST_MANIFEST': jsonEncode({
          ...trust,
          'targetBinding': 'e' * 64,
        }),
      },
      allowed: false,
      marker: null,
    ),
    (
      name: 'requested public data rejects malformed trust',
      defines: {...valid, 'CAVE_NATIVE_PAID_TRUST_MANIFEST': 'not-json'},
      allowed: false,
      marker: null,
    ),
    (
      name: 'public configuration never permits isolated beta',
      defines: {...valid, 'CAVE_ISOLATED_BETA': 'true'},
      allowed: false,
      marker: null,
    ),
    (
      name: 'public configuration never permits offline customer purpose',
      defines: {...valid, 'CAVE_RESTAURANTS_BUILD_PURPOSE': 'offline-customer'},
      allowed: false,
      marker: null,
    ),
  ];
  for (final scenario in scenarios) {
    test(scenario.name, () async {
      final result = await Process.run(dart, [
        for (final e in scenario.defines.entries) '-D${e.key}=${e.value}',
        'test/support/paid_public_config_probe.dart',
      ]);
      expect(
        result.exitCode == 0,
        scenario.allowed,
        reason: '${result.stderr}',
      );
      if (scenario.allowed) {
        expect((result.stdout as String).trim(), scenario.marker);
      }
      expect(
        '${result.stderr}',
        isNot(contains("Dart library 'dart:ui' is not available")),
      );
    });
  }
  test(
    'early Flutter runtime validation rejects unsupported paid target before binding and creates no native work',
    () {
      expect(BindingBase.debugBindingType(), isNull);
      final before = debugDefaultTargetPlatformOverride;
      try {
        if (CloudPaidBuildPolicy.requested) {
          // The explicit public fixture is valid. Hardware composition still
          // refuses unsupported targets before a Flutter binding or channel.
          expect(CloudPaidConfiguration.validatePublic(), isNotNull);
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          expect(CloudPaidBuildPolicy.verifyEntrypoint, throwsFormatException);
          expect(BindingBase.debugBindingType(), isNull);
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          expect(CloudPaidBuildPolicy.verifyEntrypoint, returnsNormally);
        } else {
          expect(CloudPaidBuildPolicy.verifyEntrypoint, returnsNormally);
        }
        expect(BindingBase.debugBindingType(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = before;
      }
    },
  );
}
