// v21: orders keep an online order's progress, type, origin, customer
// phone and tracking code; payments on dues carry a sync status so they're
// retried until they reach the cloud.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  test('a new install has the online order and payment sync columns', () async {
    final tempDir = await Directory.systemTemp.createTemp('cave_restaurants_v21_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await AppDatabase.instance.init();
    addTearDown(() => AppDatabase.instance.close());
    final db = AppDatabase.instance.db;

    Future<Set<String>> cols(String t) async => {
      for (final r in await db.rawQuery('PRAGMA table_info($t)'))
        r['name'] as String,
    };
    expect(
      await cols('orders'),
      containsAll([
        'fulfillment_status',
        'order_type',
        'origin',
        'customer_phone',
        'review_token',
      ]),
    );
    expect(await cols('due_payments'), contains('sync_status'));

    final id = await db.insert('orders', {
      'receipt_number': 'INV-1',
      'user_id': 1,
      'subtotal': 10,
      'total_amount': 10,
      'due_amount': 10,
      'source': 'web',
      'origin': 'web-whatsapp',
      'fulfillment_status': 'preparing',
      'order_type': 'delivery',
    });
    final order = OrderEntity.fromMap(
      (await db.query('orders', where: 'id = ?', whereArgs: [id])).first,
    );
    expect(order.isOnline, isTrue);
    expect(order.fulfillmentStatus, 'preparing');
    expect(order.orderType, 'delivery');
  });
}
