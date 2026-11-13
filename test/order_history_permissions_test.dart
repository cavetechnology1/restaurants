// listOrders(userId:) and orderListProvider against a real temp database:
// a cashier only ever sees the orders they themselves rang up.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

Future<int> _createUser(String username, String role) => AppDatabase.instance.db.insert(
  'users',
  {
    'username': username,
    'display_name': username,
    'role': role,
    'password_hash': 'x',
    'is_active': 1,
  },
);

int _receiptCounter = 0;

Future<void> _createOrder(int userId) => AppDatabase.instance.db.insert('orders', {
  'receipt_number': 'R-${_receiptCounter++}',
  'user_id': userId,
  'subtotal': 10,
  'discount_amount': 0,
  'tax_amount': 0,
  'total_amount': 10,
  'paid_amount': 10,
  'status': 'completed',
  'payment_method': 'cash',
  'currency_code': 'USD',
});

void main() {
  late Directory tempDir;
  late int ownerId, cashierAId, cashierBId;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_orders_perms_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();

    ownerId = await _createUser('owner2', 'owner');
    cashierAId = await _createUser('cashierA', 'cashier');
    cashierBId = await _createUser('cashierB', 'cashier');
    await _createOrder(ownerId);
    await _createOrder(cashierAId);
    await _createOrder(cashierAId);
    await _createOrder(cashierBId);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('listOrders(userId:) filters to just that user\'s orders', () async {
    final service = OrderService();
    expect(await service.listOrders(), hasLength(4));
    expect(await service.listOrders(userId: cashierAId), hasLength(2));
    expect(await service.listOrders(userId: cashierBId), hasLength(1));
    expect(
      (await service.listOrders(userId: cashierAId)).every((o) => o.userId == cashierAId),
      isTrue,
    );
  });

  test('orderListProvider shows everything to an owner, only own orders to a cashier', () async {
    final ownerContainer = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          (ref) => UserSession(id: ownerId, username: 'o', displayName: 'o', role: 'owner'),
        ),
      ],
    );
    addTearDown(ownerContainer.dispose);

    final cashierContainer = ProviderContainer(
      overrides: [
        currentUserProvider.overrideWith(
          (ref) => UserSession(id: cashierAId, username: 'a', displayName: 'a', role: 'cashier'),
        ),
      ],
    );
    addTearDown(cashierContainer.dispose);

    final ownerOrders = await ownerContainer.read(orderListProvider.future);
    final cashierOrders = await cashierContainer.read(orderListProvider.future);

    expect(ownerOrders, hasLength(4));
    expect(cashierOrders, hasLength(2));
    expect(cashierOrders.every((o) => o.userId == cashierAId), isTrue);
  });
}
