import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/auth/permissions.dart';

void main() {
  test('ingredient route preserves catalog role boundary', () {
    for (final role in ['owner', 'manager']) {
      expect(roleCanReachRoute(role, '/ingredients'), isTrue);
    }
    for (final role in <String?>[
      'cashier',
      'waiter',
      'kitchen',
      'chef',
      null,
    ]) {
      expect(roleCanReachRoute(role, '/ingredients'), isFalse);
    }
  });
  test('owner can do everything', () {
    for (final p in Permission.values) {
      expect(roleCan('owner', p), isTrue, reason: '$p');
    }
  });

  test('cashiers and waiters can only sell', () {
    for (final role in ['cashier', 'waiter']) {
      for (final p in Permission.values) {
        expect(roleCan(role, p), p == Permission.sell, reason: '$role $p');
      }
    }
  });

  test('the kitchen has no till and no gated screens', () {
    for (final p in Permission.values) {
      expect(roleCan('kitchen', p), isFalse, reason: '$p');
    }
    expect(roleCanReachRoute('kitchen', '/pos'), isFalse);
    expect(roleCanReachRoute('kitchen', '/orders'), isFalse);
    expect(roleCanReachRoute('kitchen', '/tables'), isTrue);
    expect(roleCanReachRoute('waiter', '/pos'), isTrue);
    expect(roleCanReachRoute('waiter', '/products'), isFalse);
  });

  test(
    'manager can run the shop day to day, but not touch users/backup/account',
    () {
      expect(roleCan('manager', Permission.sell), isTrue);
      expect(roleCan('manager', Permission.manageCatalog), isTrue);
      expect(roleCan('manager', Permission.manageCustomers), isTrue);
      expect(roleCan('manager', Permission.viewAnalytics), isTrue);
      expect(roleCan('manager', Permission.manualDiscount), isTrue);
      expect(roleCan('manager', Permission.viewAllOrders), isTrue);
      expect(roleCan('manager', Permission.manageShopSettings), isTrue);

      expect(roleCan('manager', Permission.manageUsers), isFalse);
      expect(roleCan('manager', Permission.manageBackup), isFalse);
      expect(roleCan('manager', Permission.manageAccountAndCloud), isFalse);
    },
  );

  test(
    'an unknown or missing role is treated as least-privileged, not trusted',
    () {
      for (final p in Permission.values) {
        expect(roleCan(null, p), isFalse, reason: '$p');
        expect(roleCan('nonsense', p), isFalse, reason: '$p');
      }
    },
  );
}
