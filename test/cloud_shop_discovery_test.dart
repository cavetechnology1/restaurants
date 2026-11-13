import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'shop discovery preserves current and legacy logos when merging account shops',
    () async {
      final root = await Directory.systemTemp.createTemp('cave_shop_logos_');
      PathProviderPlatform.instance = _Paths(root.path);
      await AppDatabase.instance.init();
      addTearDown(() async {
        await AppDatabase.instance.close();
        await root.delete(recursive: true);
      });
      final prefs = PreferencesService();
      await prefs.ensureTable();
      FlutterSecureStorage.setMockInitialValues({'cloud_sync_id_token': 'x.eyJ1c2VyX2lkIjoidTEifQ.x'});
      await prefs.setString(
        'cloud_sync_id_token',
        'x.eyJ1c2VyX2lkIjoidTEifQ.x',
      );
      await prefs.setString(
        'cloud_sync_token_expiry',
        DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
      );
      final records = [
        {'name': 'one', 'imageUrl': 'https://example.test/one.png'},
        {
          'name': 'two',
          'imageUrl': ' ',
          'logoUrl': 'https://example.test/two.png',
        },
        {'name': 'three'},
      ];
      final client = MockClient((request) async {
        expect(request.url.path, endsWith(':runQuery'));
        return http.Response(
          jsonEncode([
            for (final record in records)
              {
                'document': {
                  'name':
                      'projects/test/databases/(default)/documents/shops/${record['name']}',
                  'fields': {
                    for (final entry in record.entries)
                      entry.key: {'stringValue': entry.value},
                  },
                },
              },
          ]),
          200,
        );
      });
      final result = await http.runWithClient(
        () => CloudSyncService().discoverShopsForSignedInAccount(),
        () => client,
      );
      expect(result.success, isTrue);
      expect(result.shops!.length, 3);
      expect(result.shops![0].logoUrl, 'https://example.test/one.png');
      expect(result.shops![1].logoUrl, 'https://example.test/two.png');
      expect(result.shops![2].logoUrl, isNull);
    },
  );
}
