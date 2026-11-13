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
    'cancelling while a device token is redeemed cannot store an account session',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'cave_pairing_cancel_',
      );
      PathProviderPlatform.instance = _Paths(root.path);
      await AppDatabase.instance.init();
      addTearDown(() async {
        await AppDatabase.instance.close();
        await root.delete(recursive: true);
      });
      final prefs = PreferencesService();
      await prefs.ensureTable();
      FlutterSecureStorage.setMockInitialValues({});
      var accept = true;
      final client = MockClient((request) async {
        if (request.url.toString().contains('checkDevicePairingStatus')) {
          return http.Response(
            jsonEncode({
              'result': {
                'status': 'completed',
                'customToken': 'temporary-test-token',
              },
            }),
            200,
          );
        }
        if (request.url.toString().contains('signInWithCustomToken')) {
          accept = false;
          return http.Response(
            jsonEncode({
              'idToken': 'test-id',
              'refreshToken': 'test-refresh',
              'expiresIn': '3600',
            }),
            200,
          );
        }
        if (request.url.toString().contains('accounts:lookup')) {
          return http.Response(
            jsonEncode({
              'users': [
                {'email': 'owner@example.test'},
              ],
            }),
            200,
          );
        }
        throw StateError('Unexpected network request');
      });
      final result = await http.runWithClient(
        () => CloudSyncService().pollDevicePairing(
          'ABCDEFGH',
          shouldAccept: () => accept,
        ),
        () => client,
      );
      expect(result.status, 'cancelled');
      for (final key in [
        'cloud_sync_email',
        'cloud_sync_id_token',
        'cloud_sync_refresh_token',
      ]) {
        expect(await prefs.getString(key), isNull);
      }
    },
  );
}
