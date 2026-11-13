import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/shop_service.dart';

class Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('catalog_currency_guard_');
    PathProviderPlatform.instance = Paths(temp.path);
    await AppDatabase.instance.init();
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });
  test(
    'empty catalogue can change base; inactive legacy product blocks relabeling',
    () async {
      final shops = ShopService();
      final original = await shops.getProfile();
      await shops.updateProfile(original.copyWith(baseCurrency: 'LBP'));
      expect((await shops.getProfile()).baseCurrency, 'LBP');
      await AppDatabase.instance.db.insert('products', {
        'name': 'Synthetic inactive',
        'sku': 'X',
        'barcode': '',
        'is_active': 0,
        'sell_price': 90000,
        'cost_price': 45000,
      });
      await expectLater(shops.updateProfile(original), throwsStateError);
      expect((await shops.getProfile()).baseCurrency, 'LBP');
      final row = (await AppDatabase.instance.db.query('products')).single;
      expect(row['sell_price'], 90000);
      expect(row['cost_price'], 45000);
      await shops.updateProfile(
        (await shops.getProfile()).copyWith(name: 'Edited name'),
      );
      expect((await shops.getProfile()).name, 'Edited name');
    },
  );
}
