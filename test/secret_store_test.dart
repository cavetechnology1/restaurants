// Cloud sign-in tokens must live in the operating system's secret storage,
// never in the SQLite database that backups copy and users share.
import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/backup_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/secret_store.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

class _MemoryBackend implements SecretBackend {
  final values = <String, String>{};
  var available = true;
  var writes = 0;
  int? failOnWrite;
  bool failDelete = false;
  Future<void> Function(String key)? beforeRead;

  @override
  Future<String?> read(String key) async {
    await beforeRead?.call(key);
    if (!available) throw StateError('vault unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (!available || ++writes == failOnWrite) {
      throw StateError('vault unavailable');
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('vault delete unavailable');
    values.remove(key);
  }
}

class _BrokenBackend implements SecretBackend {
  @override
  Future<String?> read(String key) => throw StateError('no keychain');

  @override
  Future<void> write(String key, String value) =>
      throw StateError('no keychain');

  @override
  Future<void> delete(String key) => throw StateError('no keychain');
}

const _idToken = 'cloud_sync_id_token';
const _refreshToken = 'cloud_sync_refresh_token';

class _AuthCloud extends CloudSyncService {
  _AuthCloud(SecretStore store)
    : super(secretStore: store, centralAccounts: false);
  @override
  Future<void> ensureUserProfile() async {}
  @override
  Future<bool> refreshRegistration() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late PreferencesService prefs;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'cave_restaurants_secrets_',
    );
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
  });

  tearDown(() async {
    if (AppDatabase.instance.isOpen) await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test(
    'tokens go to secure storage and leave nothing in the database',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await store.set(_idToken, 'id-1');
      await store.set(_refreshToken, 'refresh-1');
      expect(backend.values, {_idToken: 'id-1', _refreshToken: 'refresh-1'});
      expect(await prefs.getString(_idToken), isNull);
      expect(await prefs.getString(_refreshToken), isNull);
      expect(await store.get(_idToken), 'id-1');
      await store.set(_idToken, 'id-2');
      expect(await store.get(_idToken), 'id-2');
    },
  );

  test(
    'legacy SQLite tokens remain untouched and are never used without migration approval',
    () async {
      await prefs.setString(_refreshToken, 'old-refresh');
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      expect(await store.get(_refreshToken), isNull);
      expect(backend.values, isEmpty);
      expect(await prefs.getString(_refreshToken), 'old-refresh');
      await store.set(_refreshToken, 'new-vault-token');
      expect(await store.get(_refreshToken), 'new-vault-token');
      expect(await prefs.getString(_refreshToken), 'old-refresh');
    },
  );

  test(
    'without a usable vault new cloud sign-in fails and writes no SQLite token',
    () async {
      final store = SecretStore(backend: _BrokenBackend(), prefs: prefs);
      await expectLater(
        store.set(_idToken, 'fallback-token'),
        throwsStateError,
      );
      expect(await prefs.getString(_idToken), isNull);
      expect(await store.get(_idToken), isNull);
    },
  );

  test(
    'explicit off-rollout compatibility retains legacy sessions without moving or deleting tokens',
    () async {
      await prefs.setString(_refreshToken, 'legacy-refresh');
      final backend = _MemoryBackend();
      final compatible = SecretStore(
        backend: backend,
        prefs: prefs,
        allowLegacyFallback: true,
      );
      expect(await compatible.get(_refreshToken), 'legacy-refresh');
      expect(backend.values, isEmpty);
      expect(await prefs.getString(_refreshToken), 'legacy-refresh');
      final unavailable = SecretStore(
        backend: _BrokenBackend(),
        prefs: prefs,
        allowLegacyFallback: true,
      );
      await expectLater(
        unavailable.set(_idToken, 'legacy-off-mode'),
        throwsStateError,
      );
      expect(await unavailable.get(_idToken), isNull);
      final strict = SecretStore(backend: _BrokenBackend(), prefs: prefs);
      expect(await strict.get(_idToken), isNull);
      await expectLater(strict.set(_idToken, 'central'), throwsStateError);
      expect(await prefs.getString(_idToken), isNull);
    },
  );
  test(
    'complete vault pair and metadata activate atomically; second write failure preserves the old pair',
    () async {
      await prefs.setString(_idToken, 'legacy-A-id');
      await prefs.setString(_refreshToken, 'legacy-A-refresh');
      final backend = _MemoryBackend();
      final store = SecretStore(
        backend: backend,
        prefs: prefs,
        allowLegacyFallback: true,
      );
      await store.storeSession(
        idToken: 'B-id',
        refreshToken: 'B-refresh',
        metadata: {'cloud_sync_email': 'B@example.test'},
      );
      final pointer = await prefs.getString(SecretStore.activeSessionKey);
      backend.failOnWrite = 2;
      await expectLater(
        store.storeSession(
          idToken: 'C-id',
          refreshToken: 'C-refresh',
          metadata: {'cloud_sync_email': 'C@example.test'},
        ),
        throwsStateError,
      );
      expect(await prefs.getString(SecretStore.activeSessionKey), pointer);
      expect(await store.get(_idToken), 'B-id');
      expect(await store.get(_refreshToken), 'B-refresh');
      expect(await prefs.getString('cloud_sync_email'), 'B@example.test');
      expect(await prefs.getString(_idToken), 'legacy-A-id');
      expect(await prefs.getString(_refreshToken), 'legacy-A-refresh');
      backend.available = false;
      expect(await store.get(_idToken), isNull);
      expect(await store.get(_refreshToken), isNull);
    },
  );
  test(
    'failed metadata transaction and cancellation never activate a staged vault pair',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await store.storeSession(
        idToken: 'old-id',
        refreshToken: 'old-refresh',
        metadata: {'cloud_sync_email': 'old@example.test'},
      );
      final pointer = await prefs.getString(SecretStore.activeSessionKey);
      await AppDatabase.instance.db.execute(
        "CREATE TRIGGER fail_session_metadata BEFORE INSERT ON app_settings WHEN NEW.key='cloud_sync_email' BEGIN SELECT RAISE(ABORT, 'synthetic interruption'); END",
      );
      await expectLater(
        store.storeSession(
          idToken: 'new-id',
          refreshToken: 'new-refresh',
          metadata: {'cloud_sync_email': 'new@example.test'},
        ),
        throwsA(isA<Exception>()),
      );
      expect(await prefs.getString(SecretStore.activeSessionKey), pointer);
      expect(await store.get(_idToken), 'old-id');
      expect(await prefs.getString('cloud_sync_email'), 'old@example.test');
      await AppDatabase.instance.db.execute(
        'DROP TRIGGER fail_session_metadata',
      );
      await expectLater(
        store.storeSession(
          idToken: 'cancelled',
          refreshToken: 'cancelled',
          shouldAccept: () => false,
        ),
        throwsStateError,
      );
      expect(await prefs.getString(SecretStore.activeSessionKey), pointer);
      expect(backend.values, hasLength(1));
    },
  );

  test(
    'failed new sign-in cannot commit email or mix the old and new vault pairs',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(
        backend: backend,
        prefs: prefs,
        allowLegacyFallback: true,
      );
      await store.storeSession(
        idToken: 'old-id',
        refreshToken: 'old-refresh',
        metadata: {'cloud_sync_email': 'old@example.test'},
      );
      backend.failOnWrite = 2;
      final cloud = CloudSyncService(
        secretStore: store,
        centralAccounts: false,
      );
      final result = await http.runWithClient(
        () => cloud.signIn('new@example.test', 'synthetic-password'),
        () => MockClient(
          (_) async => http.Response(
            '{"idToken":"new-id","refreshToken":"new-refresh","localId":"new-uid","expiresIn":"3600"}',
            200,
          ),
        ),
      );
      expect(result.success, false);
      expect(await prefs.getString('cloud_sync_email'), 'old@example.test');
      expect(await store.get(_idToken), 'old-id');
      expect(await store.get(_refreshToken), 'old-refresh');
    },
  );
  test('clearing the session removes both tokens everywhere', () async {
    final backend = _MemoryBackend();
    final store = SecretStore(backend: backend, prefs: prefs);
    await store.set(_idToken, 'a');
    await store.set(_refreshToken, 'b');
    await prefs.setString(_idToken, 'stale');
    await store.clearSession();
    expect(backend.values, isEmpty);
    expect(await store.get(_idToken), isNull);
    expect(await store.get(_refreshToken), isNull);
  });
  test(
    'failed vault deletion cannot revive per-key credentials after logout',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(
        backend: backend,
        prefs: prefs,
        allowLegacyFallback: true,
      );
      await store.set(_idToken, 'old-id');
      await store.set(_refreshToken, 'old-refresh');
      backend.failDelete = true;
      await store.clearSession();
      expect(backend.values[_idToken], 'old-id');
      expect(await store.get(_idToken), isNull);
      expect(await store.get(_refreshToken), isNull);
      expect(await store.migrationProof(_idToken), isNull);
      expect(await prefs.getBool(SecretStore.sessionDisabledKey), true);
    },
  );
  test(
    'replaced and staged envelopes are removed or tracked for explicit cleanup',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await store.storeSession(idToken: 'A', refreshToken: 'A-refresh');
      final old = await prefs.getString(SecretStore.activeSessionKey);
      await store.storeSession(idToken: 'B', refreshToken: 'B-refresh');
      expect(backend.values.containsKey(old), false);
      expect(backend.values, hasLength(1));
      backend.failDelete = true;
      await store.clearSession();
      expect(await store.get(_idToken), isNull);
      expect(await prefs.getString(SecretStore.knownVaultKeysKey), isNotNull);
      backend.failDelete = false;
      await store.clearSession();
      expect(backend.values, isEmpty);
      expect(await prefs.getString(SecretStore.knownVaultKeysKey), isNull);
    },
  );
  test(
    'late refresh A cannot overwrite a newer successful B vault commit',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await store.storeSession(
        idToken: 'A',
        refreshToken: 'A-refresh',
        metadata: {'cloud_sync_email': 'a@example.test'},
      );
      final revisionA = await prefs.getString(
        SecretStore.credentialRevisionKey,
      );
      expect(revisionA, isNotNull);
      final staged = Completer<void>(), release = Completer<void>();
      backend.beforeRead = (key) async {
        if (!staged.isCompleted &&
            backend.values[key]?.contains('stale-id-A') == true) {
          staged.complete();
          await release.future;
        }
      };
      final attempt = store.storeSession(
        idToken: 'stale-id-A',
        refreshToken: 'stale-refresh-A',
        expectedRevision: revisionA,
        requireUnchangedRevision: true,
        metadata: {'cloud_sync_email': 'stale@example.test'},
      );
      final denied = expectLater(
        attempt,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'reason',
            'session_changed',
          ),
        ),
      );
      String? pointerB, revisionB;
      try {
        await staged.future.timeout(const Duration(seconds: 5));
        await store.storeSession(
          idToken: 'B',
          refreshToken: 'B-refresh',
          metadata: {'cloud_sync_email': 'b@example.test'},
        );
        pointerB = await prefs.getString(SecretStore.activeSessionKey);
        revisionB = await prefs.getString(SecretStore.credentialRevisionKey);
        expect(pointerB, isNotNull);
        expect(revisionB, isNot(revisionA));
      } finally {
        release.complete();
        await denied;
      }
      expect(await prefs.getString(SecretStore.activeSessionKey), pointerB);
      expect(
        await prefs.getString(SecretStore.credentialRevisionKey),
        revisionB,
      );
      expect(await prefs.getString('cloud_sync_email'), 'b@example.test');
      expect(await store.get(_idToken), 'B');
      expect(await store.get(_refreshToken), 'B-refresh');
      expect(backend.values.keys, [pointerB]);
      expect(
        jsonDecode((await prefs.getString(SecretStore.knownVaultKeysKey))!),
        [pointerB],
      );
      expect(await prefs.getString(_idToken), isNull);
      expect(await prefs.getString(_refreshToken), isNull);
    },
  );

  test(
    'retired Shops lookup and password sign-in cannot refresh or replace a preserved vault session',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await store.storeSession(
        idToken: 'A',
        refreshToken: 'A-refresh',
        metadata: {
          'cloud_sync_email': 'a@example.test',
          'cloud_sync_token_expiry': DateTime.utc(2000).toIso8601String(),
        },
      );
      await prefs.setString('cloud_sync_shop_id', 'saved-legacy-shop');
      final before = await AppDatabase.instance.db.query(
        'app_settings',
        orderBy: 'key',
      );
      final secrets = Map.of(backend.values), writes = backend.writes;
      final clientCalls = <Uri>[];
      final cloud = _AuthCloud(store);
      await http.runWithClient(
        () async {
          expect((await cloud.fetchShopDocument()).error, isNotNull);
          expect(
            (await cloud.signIn('b@example.test', 'synthetic')).success,
            isFalse,
          );
        },
        () => MockClient((req) async {
          clientCalls.add(req.url);
          return http.Response('{}', 503);
        }),
      );
      expect(clientCalls, isEmpty);
      expect(backend.writes, writes);
      expect(backend.values, secrets);
      expect(
        await AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        before,
      );
    },
  );
  test(
    'vault-required mode never validates preserved plaintext as current proof',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await prefs.setString(_idToken, 'plaintext-A');
      await prefs.setString(_refreshToken, 'plaintext-A-refresh');
      await store.storeSession(idToken: 'B', refreshToken: 'B-refresh');
      backend.available = false;
      expect(await store.migrationProof(_idToken), isNull);
      expect(await store.migrationProof(_refreshToken), isNull);
      expect(await prefs.getString(_idToken), 'plaintext-A');
    },
  );

  test(
    'backups never contain the cloud sign-in, even one left by an older version',
    () async {
      await prefs.setString(_idToken, 'secret-id-token');
      await prefs.setString(_refreshToken, 'secret-refresh-token');
      await prefs.setString('cloud_sync_email', 'owner@example.com');
      final zip = await BackupService().createBackup();
      final archive = ZipDecoder().decodeBytes(await File(zip).readAsBytes());
      final database = archive.files.firstWhere((f) => f.name.endsWith('.db'));
      final copy = File(p.join(tempDir.path, 'extracted.db'));
      await copy.writeAsBytes(database.content as List<int>);
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(copy.path);
      try {
        final rows = await db.query('app_settings');
        final keys = {for (final row in rows) row['key']: row['value']};
        expect(keys.containsKey(_idToken), isFalse);
        expect(keys.containsKey(_refreshToken), isFalse);
        expect(keys['cloud_sync_email'], 'owner@example.com');
      } finally {
        await db.close();
      }
      for (final file in archive.files.where((f) => f.isFile)) {
        final bytes = file.content as List<int>;
        final text = String.fromCharCodes(bytes);
        expect(
          text.contains('secret-refresh-token'),
          isFalse,
          reason: file.name,
        );
        expect(text.contains('secret-id-token'), isFalse, reason: file.name);
      }
      expect(await prefs.getString(_idToken), 'secret-id-token');
    },
  );
  test(
    'proof read racing a new vault commit never falls back to the old plaintext account',
    () async {
      final backend = _MemoryBackend();
      final store = SecretStore(backend: backend, prefs: prefs);
      await prefs.setString(_idToken, 'plaintext-A');
      final entered = Completer<void>(), release = Completer<void>();
      var block = true;
      backend.beforeRead = (key) async {
        if (key == _idToken && block) {
          block = false;
          entered.complete();
          await release.future;
        }
      };
      final proof = store.migrationProof(_idToken);
      await entered.future;
      await store.storeSession(idToken: 'B', refreshToken: 'B-refresh');
      release.complete();
      expect(await proof, isNull);
      expect(await store.get(_idToken), 'B');
    },
  );
}
