import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/sync_scheduler.dart';
import 'package:cave_restaurants/core/services/help_service.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pos_standalone_test_');
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await dir.delete(recursive: true);
  });
  test('retail release has no legacy cloud capability', () {
    expect(PosProductBoundary.legacyShopsEnabled, isFalse);
    expect(PosProductBoundary.backendProjectId, 'cave-restaurants');
    expect(PosProductBoundary.independentBackendReady, isFalse);
    for (final page in [
      SettingsPages.account,
      SettingsPages.cloudSync,
      SettingsPages.subscription,
      SettingsPages.legacyAccountCloud,
    ]) {
      expect(resolveSettingsPage(page).page, SettingsPages.localOwner);
    }
  });
  test('stored old links cannot enable sync and are not deleted', () async {
    final prefs = PreferencesService();
    await prefs.setBool('cloud_sync_enabled', true);
    await prefs.setString('cloud_sync_shop_id', 'preserved-test-shop');
    final cloud = CloudSyncService(
      centralAccounts: true,
      canonicalProfiles: true,
    );
    expect(await cloud.fetchCanonicalAccountProfile(), isNull);
    expect(await cloud.isSyncEnabled(), isFalse);
    expect(await cloud.isPosSyncEnabled(), isFalse);
    expect(await cloud.getLinkedShopId(), 'preserved-test-shop');
    expect((await cloud.signInWithAccounts()).success, isFalse);
    await SyncScheduler(cloud).runPushSweep();
    await SyncScheduler(cloud).runPullSweep();
    expect(await prefs.getString('cloud_sync_shop_id'), 'preserved-test-shop');
  });
  test('legacy public fetch and proxy probes cannot dispatch', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('{}', 200);
    });
    await http.runWithClient(() async {
      await CloudSyncService().fetchPlatformDefaultDarkTheme();
      await CloudSyncService().fetchSupportContact();
      expect(await HelpService(client: client).refresh(), isNull);
      expect(await ApiRoute.check(client: client), isNull);
    }, () => client);
    expect(requests, 0);
    ApiRoute.viaProxyForTest = true;
    final uri = Uri.parse(
      'https://disabled.invalid',
    );
    expect(ApiRoute.route(uri), uri);
    ApiRoute.viaProxyForTest = false;
  });
}
