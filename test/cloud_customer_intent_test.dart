import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final packages =
      jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
          as Map;
  final flutter = Directory.fromUri(
    Uri.parse(packages['flutterRoot'] as String),
  );
  final dart = '${flutter.path}/bin/cache/dart-sdk/bin/dart';
  final target = CloudBackendTarget(
    project: 'demo-cave-cloud',
    database: '(default)',
    namespace: 'cloud_tenant_sets/qualification',
    publicOrigin: 'https://cloud.fixture.test',
    accountsOrigin: 'https://accounts.fixture.test',
    accountsAudience: 'https://cloud.audience.test',
  );
  final profile = jsonEncode({
    'schema': 1,
    'mode': 'qualified-release',
    'target': target.toJson(),
    'targetBinding': target.binding,
    'qualificationSha256': 'a' * 64,
  });
  final valid = <String, String>{
    'dart.vm.product': 'true',
    'CAVE_RESTAURANTS_BUILD_PURPOSE': 'cloud-customer',
    'CAVE_NATIVE_CLOUD_SETUP_ENABLED': 'true',
    'CAVE_NATIVE_CLOUD_MODE': 'qualified-release',
    'CAVE_NATIVE_CLOUD_PROFILE': profile,
    'CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256': 'b' * 64,
  };
  final scenarios = <
    ({String name, Map<String, String> defines, bool allowed})
  >[
    (
      name: 'exact qualified Cloud customer source intent',
      defines: valid,
      allowed: true,
    ),
    for (final key in [
      'CAVE_NATIVE_CLOUD_SETUP_ENABLED',
      'CAVE_NATIVE_CLOUD_MODE',
      'CAVE_NATIVE_CLOUD_PROFILE',
      'CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256',
    ])
      (
        name: 'Cloud customer rejects missing $key',
        defines: {...valid}..remove(key),
        allowed: false,
      ),
    for (final key in [
      'CAVE_ACCOUNTS_ENABLED',
      'CAVE_POS_CANONICAL_PROFILE_ENABLED',
      'CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED',
      'CAVE_POS_LEGACY_SHOPS_ENABLED',
      'CAVE_POS_RESTAURANT_ENABLED',
      'CAVE_POS_QA',
      'CAVE_ISOLATED_BETA',
      'CAVE_NATIVE_INGREDIENT_RESTART_QA',
      'CAVE_QA_INGREDIENT_ACTIVATION',
    ])
      (
        name: 'Cloud customer rejects incompatible $key',
        defines: {...valid, key: 'true'},
        allowed: false,
      ),
    for (final digest in [
      'CAVE_POS_CLOUD_ACCEPTANCE_SHA256',
      'CAVE_RESTAURANTS_RELEASE_ACCEPTANCE_SHA256',
      'CAVE_RESTAURANTS_OFFLINE_ACCEPTANCE_SHA256',
      'CAVE_POS_RELEASE_ACCEPTANCE_SHA256',
      'CAVE_POS_OFFLINE_ACCEPTANCE_SHA256',
    ])
      (
        name: 'Cloud customer rejects reused $digest',
        defines: {...valid, digest: 'c' * 64},
        allowed: false,
      ),
    for (final digest in ['', 'short', 'Z' * 64])
      (
        name: 'Cloud customer rejects invalid acceptance $digest',
        defines: {...valid, 'CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256': digest},
        allowed: false,
      ),
    for (final purpose in [
      'development',
      'validation',
      'customer',
      'offline-customer',
      'isolated-beta',
    ])
      (
        name: 'qualified profile does not activate $purpose',
        defines: {...valid, 'CAVE_RESTAURANTS_BUILD_PURPOSE': purpose},
        allowed: false,
      ),
    (
      name: 'wrong target binding refused before app startup',
      defines: {
        ...valid,
        'CAVE_NATIVE_CLOUD_PROFILE': profile.replaceFirst(
          target.binding,
          '0' * 64,
        ),
      },
      allowed: false,
    ),
    (
      name: 'isolated beta forbids even dormant development Cloud mode',
      defines: {
        'dart.vm.product': 'true',
        'CAVE_RESTAURANTS_BUILD_PURPOSE': 'isolated-beta',
        'CAVE_ISOLATED_BETA': 'true',
        'CAVE_NATIVE_CLOUD_MODE': 'development',
      },
      allowed: false,
    ),
    (
      name: 'offline customer forbids even dormant development Cloud mode',
      defines: {
        'dart.vm.product': 'true',
        'CAVE_RESTAURANTS_BUILD_PURPOSE': 'offline-customer',
        'CAVE_POS_OFFLINE_ACCEPTANCE_SHA256': 'd' * 64,
        'CAVE_NATIVE_CLOUD_MODE': 'development',
      },
      allowed: false,
    ),
    (
      name: 'ordinary development remains disabled without profile activation',
      defines: {},
      allowed: true,
    ),
  ];
  for (final scenario in scenarios) {
    test(scenario.name, () async {
      final result = await Process.run(dart, [
        for (final entry in scenario.defines.entries)
          '-D${entry.key}=${entry.value}',
        'test/support/identity_build_probe.dart',
      ]);
      expect(
        result.exitCode == 0,
        scenario.allowed,
        reason: '${result.stdout}\n${result.stderr}',
      );
      expect(
        '${result.stdout}'.contains('Synthetic build-intent probe passed'),
        scenario.allowed,
      );
    });
  }
}
