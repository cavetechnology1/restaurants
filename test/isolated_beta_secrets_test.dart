import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';

const _vaultChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

class _Vault {
  final calls =
      <({String operation, String key, Map<String, String> options})>[];
  final values = <String, String>{};
  String slot(String key, Map<String, String> options) =>
      '${options['accountName']}|$key';
  Future<Object?> handle(MethodCall call) async {
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    final key = arguments['key'] as String;
    final options = Map<String, String>.from(arguments['options'] as Map);
    calls.add((operation: call.method, key: key, options: options));
    switch (call.method) {
      case 'write':
        values[slot(key, options)] = arguments['value'] as String;
        return null;
      case 'read':
        return values[slot(key, options)];
      case 'delete':
        values.remove(slot(key, options));
        return null;
      case 'containsKey':
        return values.containsKey(slot(key, options));
      default:
        throw StateError('bulk or unknown vault method forbidden');
    }
  }
}

class _Prefs extends PreferencesService {
  final values = <String, String>{};
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async {
    values[key] = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Vault fake;
  late Directory base;
  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    IsolatedBetaRuntime.resetForTesting();
    fake = _Vault();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, fake.handle);
    final temp = await Directory.systemTemp.createTemp('owned-secrets-');
    base = Directory(await temp.resolveSymbolicLinks());
  });
  tearDown(() async {
    IsolatedBetaRuntime.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, null);
    debugDefaultTargetPlatformOverride = null;
    await base.delete(recursive: true);
  });
  Future<void> prepare() => IsolatedBetaRuntime.prepare(
    identityProbe:
        () async => {
          'appId': IsolatedBetaRuntime.appId,
          'appName': IsolatedBetaRuntime.appName,
          'appVersion': '1.0.0',
          'appBuild': '1',
        },
    supportCandidateProbe:
        () async =>
            '${base.path}/Library/Application Support/${IsolatedBetaRuntime.betaAppId}',
    isMacOS: true,
  );
  test(
    'actual native adapters do not dispatch before beta readiness',
    () async {
      const vault = OsCredentialVault();
      final store = SecretStore(prefs: _Prefs());
      if (IsolatedBetaRuntime.enabled) {
        await expectLater(
          Future.sync(() => vault.read('probe')),
          throwsStateError,
        );
        await expectLater(
          Future.sync(() => vault.write('probe', 'value')),
          throwsStateError,
        );
        await expectLater(
          Future.sync(() => vault.delete('probe')),
          throwsStateError,
        );
        await expectLater(store.set('probe', 'value'), throwsStateError);
        expect(await store.get('probe'), isNull);
        await store.delete('probe');
        expect(fake.calls, isEmpty);
      } else {
        await vault.write('probe', 'value');
        expect(await vault.read('probe'), 'value');
        await vault.delete('probe');
        expect(fake.calls.map((e) => e.operation), ['write', 'read', 'delete']);
        expect(fake.calls.every((e) => e.key == 'restaurants_probe'), isTrue);
      }
    },
  );
  test(
    'SecretStore and Accounts use isolated keys and exact macOS options with canonical canaries',
    () async {
      await prepare();
      final canonicalOptions =
          const MacOsOptions(useDataProtectionKeyChain: false).toMap();
      fake.values[fake.slot('restaurants_probe', canonicalOptions)] =
          'canonical sentinel';
      final store = SecretStore(prefs: _Prefs());
      await store.set('probe', 'secret');
      expect(await store.get('probe'), 'secret');
      await store.delete('probe');
      final secretCalls = List.of(fake.calls);
      fake.calls.clear();
      const vault = OsCredentialVault();
      await vault.write('probe', 'account');
      expect(await vault.read('probe'), 'account');
      await vault.delete('probe');
      for (final call in secretCalls) {
        expect(
          call.key,
          IsolatedBetaRuntime.enabled
              ? '${IsolatedBetaRuntime.betaAppId}.secret.v1.probe'
              : 'restaurants_probe',
        );
      }
      for (final call in fake.calls) {
        expect(
          call.key,
          IsolatedBetaRuntime.enabled
              ? '${IsolatedBetaRuntime.betaAppId}.accounts.v1.probe'
              : 'restaurants_probe',
        );
      }
      for (final call in [...secretCalls, ...fake.calls]) {
        expect(
          call.options,
          IsolatedBetaRuntime.enabled
              ? const MacOsOptions(
                accountName: '${IsolatedBetaRuntime.betaAppId}.vault.v1',
                useDataProtectionKeyChain: false,
              ).toMap()
              : canonicalOptions,
        );
      }
      if (IsolatedBetaRuntime.enabled) {
        expect(
          fake.values[fake.slot('restaurants_probe', canonicalOptions)],
          'canonical sentinel',
        );
      }
    },
  );
  test(
    'supplied Accounts storage cannot override beta service options',
    () async {
      await prepare();
      const supplied = FlutterSecureStorage(
        mOptions: MacOsOptions(accountName: 'supplied-production-service'),
      );
      const vault = OsCredentialVault(supplied);
      await vault.write('session', 'value');
      expect(await vault.read('session'), 'value');
      await vault.delete('session');
      expect(fake.calls.map((e) => e.operation), ['write', 'read', 'delete']);
      for (final call in fake.calls) {
        expect(
          call.options['accountName'],
          IsolatedBetaRuntime.enabled
              ? '${IsolatedBetaRuntime.betaAppId}.vault.v1'
              : 'supplied-production-service',
        );
        expect(
          call.key,
          IsolatedBetaRuntime.enabled
              ? '${IsolatedBetaRuntime.betaAppId}.accounts.v1.session'
              : 'restaurants_session',
        );
      }
    },
  );
}
