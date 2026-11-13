import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

// The existing Cave Shops firestore.rules /shops/{shopId}/tills/{tillId}
// allowlist. Keep the actual serialized request within this shared contract.
const _allowedFields = {
  'name',
  'branchId',
  'branchName',
  'platform',
  'lastSyncAt',
  'pendingCount',
  'appVersion',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late PathProviderPlatform previousPaths;
  late CloudSyncService cloud;
  late PreferencesService prefs;
  late List<http.Request> requests;
  final lastFullSync = DateTime.utc(2026, 10, 9, 10);
  const failures = {'products': 'NETWORK_UNAVAILABLE'};

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_till_heartbeat_');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(temp.path);
    await AppDatabase.instance.init();
    prefs = PreferencesService();
    await prefs.ensureTable();
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token': 'synthetic-till-token',
    });
    await prefs.setString('cloud_sync_shop_id', 'synthetic-shop');
    await prefs.setString('till_id', 'synthetic-till');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    await prefs.setString(
      'cloud_last_full_sync',
      lastFullSync.toIso8601String(),
    );
    await prefs.setString('cloud_sync_failures', jsonEncode(failures));
    cloud = CloudSyncService();
    requests = [];
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    FlutterSecureStorage.setMockInitialValues({});
    await temp.delete(recursive: true);
  });

  Future<void> report({
    String? branchId,
    String? branchName,
    int pendingCount = 0,
    int statusCode = 200,
    bool unreachable = false,
  }) => http.runWithClient(
    () => cloud.reportTillSync(
      tillId: 'synthetic-till',
      name: 'Counter 1',
      branchId: branchId,
      branchName: branchName,
      pendingCount: pendingCount,
      appVersion: '1.2.1+5',
    ),
    () => MockClient((request) async {
      requests.add(request);
      if (unreachable) throw const SocketException('Synthetic offline test');
      return http.Response('{}', statusCode);
    }),
  );

  Future<void> expectLocalStateUnchanged() async {
    expect(await prefs.getString('cloud_sync_shop_id'), 'synthetic-shop');
    expect(await prefs.getString('till_id'), 'synthetic-till');
    expect(await cloud.getLastFullSync(), lastFullSync);
    expect(await cloud.getSyncFailures(), failures);
  }

  for (final pendingCount in [0, 3]) {
    test(
      'till heartbeat sends only allowed fields with $pendingCount pending',
      () async {
        final before = DateTime.now().toUtc();
        await report(
          branchId: 'synthetic-branch',
          branchName: 'Main Branch',
          pendingCount: pendingCount,
        );
        final after = DateTime.now().toUtc();

        // Assertions must be outside the HTTP callback: reportTillSync catches
        // failures, so an assertion thrown inside that callback can be swallowed.
        expect(requests, hasLength(1));
        final request = requests.single;
        expect(request.method, 'PATCH');
        expect(
          request.url.path,
          '/v1/projects/restaurants-unconfigured/databases/(default)/documents/'
          'shops/synthetic-shop/tills/synthetic-till',
        );
        expect(request.headers['Authorization'], 'Bearer synthetic-till-token');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body.keys, unorderedEquals(['fields']));
        final fields = body['fields'] as Map<String, dynamic>;
        expect(fields.keys, unorderedEquals(_allowedFields));
        expect(
          request.url.queryParametersAll['updateMask.fieldPaths'],
          unorderedEquals(_allowedFields),
        );
        expect(fields['pendingCount'], {'integerValue': '$pendingCount'});
        expect(fields['lastSyncAt'], contains('timestampValue'));
        final values = decodeFirestoreFields(fields);
        final syncedAt = values.remove('lastSyncAt') as DateTime;
        expect(syncedAt.isUtc, isTrue);
        expect(syncedAt.isBefore(before), isFalse);
        expect(syncedAt.isAfter(after), isFalse);
        expect(values, {
          'name': 'Counter 1',
          'branchId': 'synthetic-branch',
          'branchName': 'Main Branch',
          'platform': 'desktop',
          'pendingCount': pendingCount,
          'appVersion': '1.2.1+5',
        });
        await expectLocalStateUnchanged();
      },
    );
  }

  test(
    'unselected branch keeps the existing empty-string wire values',
    () async {
      await report();
      expect(requests, hasLength(1));
      final fields = (jsonDecode(requests.single.body) as Map)['fields'] as Map;
      expect(fields['branchId'], {'stringValue': ''});
      expect(fields['branchName'], {'stringValue': ''});
    },
  );

  test('local diagnostic corruption cannot suppress the heartbeat', () async {
    await prefs.setString('cloud_sync_failures', 'malformed local diagnostic');
    await report();
    expect(requests, hasLength(1));
    expect(
      await prefs.getString('cloud_sync_failures'),
      'malformed local diagnostic',
    );
  });

  for (final statusCode in [403, 503]) {
    test(
      'HTTP $statusCode stays best effort and preserves local state',
      () async {
        await report(statusCode: statusCode);
        expect(requests, hasLength(1));
        await expectLocalStateUnchanged();
      },
    );
  }

  test(
    'offline heartbeat stays best effort and preserves local state',
    () async {
      await report(unreachable: true);
      expect(requests, hasLength(1));
      await expectLocalStateUnchanged();
    },
  );

  test('unlinked shop never sends a heartbeat', () async {
    await AppDatabase.instance.db.delete(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['cloud_sync_shop_id'],
    );
    await report();
    expect(requests, isEmpty);
  });

  test('signed-out till never sends a heartbeat', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await report();
    expect(requests, isEmpty);
  });
}
