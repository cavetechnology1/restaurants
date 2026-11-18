import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final config =
      jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
          as Map;
  final sdk = Directory.fromUri(Uri.parse(config['flutterRoot'] as String));
  final dart =
      '${sdk.path}/bin/cache/dart-sdk/bin/dart${Platform.isWindows ? '.exe' : ''}';
  const purpose = 'CAVE_RESTAURANTS_BUILD_PURPOSE';
  const beta = '-DCAVE_ISOLATED_BETA=true';
  const release = '-Ddart.vm.product=true';
  const explicit = '-D$purpose=isolated-beta';
  final cases = <({String name, List<String> defines, bool allowed})>[
    (
      name: 'ordinary non-beta development unchanged',
      defines: [],
      allowed: true,
    ),
    (
      name: 'debug beta fixture needs no release purpose',
      defines: [beta],
      allowed: true,
    ),
    (
      name: 'explicit beta release candidate',
      defines: [release, beta, explicit],
      allowed: true,
    ),
    (
      name: 'explicit beta intent without beta channel',
      defines: [release, explicit],
      allowed: false,
    ),
    (
      name: 'debug explicit beta intent without channel',
      defines: [explicit],
      allowed: false,
    ),
    for (final value in [
      '',
      'development',
      'validation',
      'customer',
      'offline-customer',
      'typo',
    ])
      (
        name: 'beta release rejects purpose $value',
        defines: [release, beta, if (value.isNotEmpty) '-D$purpose=$value'],
        allowed: false,
      ),
    for (final flag in [
      'CAVE_ACCOUNTS_ENABLED',
      'CAVE_POS_CANONICAL_PROFILE_ENABLED',
      'CAVE_RESTAURANTS_CANONICAL_PROFILE_ENABLED',
      'CAVE_POS_LEGACY_SHOPS_ENABLED',
      'CAVE_NATIVE_CLOUD_SETUP_ENABLED',
      'CAVE_POS_RESTAURANT_ENABLED',
      'CAVE_POS_QA',
      'CAVE_NATIVE_INGREDIENT_RESTART_QA',
      'CAVE_QA_INGREDIENT_ACTIVATION',
    ])
      (
        name: 'beta release rejects $flag',
        defines: [release, beta, explicit, '-D$flag=true'],
        allowed: false,
      ),
    for (final digest in [
      'CAVE_POS_RELEASE_ACCEPTANCE_SHA256',
      'CAVE_POS_OFFLINE_ACCEPTANCE_SHA256',
    ])
      for (final value in ['short', '1' * 64])
        (
          name: 'beta rejects reused $digest $value',
          defines: [release, beta, explicit, '-D$digest=$value'],
          allowed: false,
        ),
    (name: 'non-beta release unchanged', defines: [release], allowed: true),
    (
      name: 'non-beta unknown intent unchanged',
      defines: [release, '-D$purpose=typo'],
      allowed: true,
    ),
  ];
  for (final scenario in cases) {
    test(scenario.name, () async {
      final result = await Process.run(dart, [
        ...scenario.defines,
        'test/support/isolated_beta_intent_probe.dart',
      ]);
      expect(
        result.exitCode == 0,
        scenario.allowed,
        reason: '${result.stdout}\n${result.stderr}',
      );
      expect(
        '${result.stdout}'.contains('Synthetic isolated-beta intent passed'),
        scenario.allowed,
      );
    });
  }
}
