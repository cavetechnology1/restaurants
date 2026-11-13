import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class ShopService {
  final _db = AppDatabase.instance;

  Future<ShopProfile> getProfile() async {
    final rows = await _db.db.query('shop_profile', where: 'id = 1');
    return ShopProfile.fromMap(rows.first);
  }

  Future<void> updateProfile(ShopProfile profile) async {
    final map = profile.toMap()..remove('id');
    await _db.db.transaction((tx) async {
      final current = (await tx.query('shop_profile', where: 'id=1')).single;
      if (current['base_currency'] != profile.baseCurrency &&
          (await tx.query('products', columns: ['id'], limit: 1)).isNotEmpty) {
        throw StateError('CATALOG_CURRENCY_MIGRATION_REQUIRED');
      }
      await tx.update('shop_profile', map, where: 'id=1');
    });
  }
}
