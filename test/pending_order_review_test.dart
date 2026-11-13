import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/pending_order_review.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;
  late int owner;
  setUp(() async {
    previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('order_review_');
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    final db = AppDatabase.instance.db;
    owner = await db.insert('users', {
      'username': 'review-owner',
      'display_name': 'Owner',
      'role': 'owner',
      'password_hash': 'test',
    });
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test(
    'inspects pending orders and payments without mutating financial records',
    () async {
      final db = AppDatabase.instance.db;
      Future<int> order(
        String receipt,
        String status,
        String? actor,
        String? shop,
      ) => db.insert('orders', {
        'receipt_number': receipt,
        'user_id': owner,
        'subtotal': 12.0,
        'total_amount': 12.0,
        'due_amount': 5.0,
        'sync_status': status,
        'cloud_actor_uid': actor,
        'cloud_shop_id': shop,
      });
      final a = await order('matching', 'pending', 'actor', 'shop');
      final b = await order('legacy', 'synced', null, null);
      await order('other', 'pending', 'other', 'shop');
      await order('complete', 'synced', 'actor', 'shop');
      await db.insert('due_payments', {
        'order_id': b,
        'user_id': owner,
        'amount': 3.0,
        'method': 'cash',
        'cloud_payment_id': 'payment-ref',
      });
      await db.insert('due_payments', {
        'order_id': a,
        'user_id': owner,
        'amount': 2.0,
        'method': 'cash',
        'cloud_actor_uid': 'actor',
        'cloud_shop_id': 'shop',
      });
      final beforeOrders = await db.query('orders', orderBy: 'id');
      final beforePayments = await db.query('due_payments', orderBy: 'id');
      final service = PendingOrderReviewService();
      final review = await service.load(
        localOwnerId: owner,
        currentActor: 'actor',
        currentShop: 'shop',
      );
      final byReceipt = {for (final o in review.orders) o.receipt: o};
      expect(byReceipt.keys, containsAll(['matching', 'legacy', 'other']));
      expect(byReceipt.length, 3);
      expect(byReceipt['matching']!.identity, 'matching');
      expect(byReceipt['legacy']!.identity, 'missing');
      expect(byReceipt['legacy']!.payments.single.reference, 'payment-ref');
      expect(byReceipt['legacy']!.payments.single.amount, 3);
      expect(byReceipt['other']!.identity, 'different');
      final unavailable = await service.load(
        localOwnerId: owner,
        currentActor: null,
        currentShop: null,
      );
      expect(
        unavailable.orders.firstWhere((o) => o.receipt == 'matching').identity,
        'unavailable',
      );
      expect(await db.query('orders', orderBy: 'id'), beforeOrders);
      expect(await db.query('due_payments', orderBy: 'id'), beforePayments);
    },
  );

  test(
    'requires an active local owner and pages without dropping records',
    () async {
      final db = AppDatabase.instance.db;
      final cashier = await db.insert('users', {
        'username': 'cashier',
        'display_name': 'Cashier',
        'role': 'cashier',
        'password_hash': 'test',
      });
      final batch = db.batch();
      for (var i = 0; i < 101; i++) {
        batch.insert('orders', {
          'receipt_number': 'r$i',
          'user_id': owner,
          'subtotal': 1.0,
          'total_amount': 1.0,
        });
      }
      await batch.commit(noResult: true);
      final service = PendingOrderReviewService();
      await expectLater(
        service.load(
          localOwnerId: cashier,
          currentActor: null,
          currentShop: null,
        ),
        throwsStateError,
      );
      final first = await service.load(
        localOwnerId: owner,
        currentActor: null,
        currentShop: null,
      );
      final next = await service.load(
        localOwnerId: owner,
        currentActor: null,
        currentShop: null,
        offset: 100,
      );
      expect(first.orders.length, 100);
      expect(first.hasMore, isTrue);
      expect(next.orders.length, 1);
      expect(next.hasMore, isFalse);
      expect(
        {
          for (final o in [...first.orders, ...next.orders]) o.receipt,
        }.length,
        101,
      );
      await db.update(
        'users',
        {'is_active': 0},
        where: 'id=?',
        whereArgs: [owner],
      );
      await expectLater(
        service.load(
          localOwnerId: owner,
          currentActor: null,
          currentShop: null,
        ),
        throwsStateError,
      );
      expect((await db.query('orders')).length, 101);
    },
  );
  test(
    'refresh-only holds remain visible and inspection changes nothing',
    () async {
      final db = AppDatabase.instance.db;
      final id = await db.insert('orders', {
        'receipt_number': 'held',
        'user_id': owner,
        'subtotal': 10.0,
        'total_amount': 10.0,
        'due_amount': 7.0,
        'sync_status': 'synced',
        'cloud_id': 'server-order-123',
      });
      await db.insert('cloud_order_refresh_versions', {
        'cloud_id': 'server-order-123',
        'seconds': 100,
        'nanos': 42,
        'must_refresh': 1,
      });
      final before = await db.query('orders', where: 'id=?', whereArgs: [id]);
      final fences = await db.query('cloud_order_refresh_versions');
      expect(await CloudSyncService().hasOrderReviewRequired(), isTrue);
      final review = await PendingOrderReviewService().load(
        localOwnerId: owner,
        currentActor: null,
        currentShop: null,
      );
      expect(review.orders.single.cloudOrderReference, 'server-order-123');
      expect(review.orders.single.hasRefreshHold, isTrue);
      expect(review.orders.single.requiresManualReview, isFalse);
      expect(review.orders.single.hasConflict, isFalse);
      expect(await db.query('orders', where: 'id=?', whereArgs: [id]), before);
      expect(await db.query('cloud_order_refresh_versions'), fences);
      expect(await db.query('due_payments'), isEmpty);
      await db.update('cloud_order_refresh_versions', {
        'seconds': null,
        'nanos': null,
      });
      final manual = await PendingOrderReviewService().load(
        localOwnerId: owner,
        currentActor: null,
        currentShop: null,
      );
      expect(manual.orders.single.requiresManualReview, isTrue);
      expect(manual.orders.single.hasRefreshHold, isTrue);
      expect(await db.query('orders', where: 'id=?', whereArgs: [id]), before);
      await db.update('cloud_order_refresh_versions', {
        'seconds': 100,
        'nanos': -1,
      });
      final invalid = await PendingOrderReviewService().load(
        localOwnerId: owner,
        currentActor: null,
        currentShop: null,
      );
      expect(invalid.orders.single.requiresManualReview, isTrue);
      await db.update('cloud_order_refresh_versions', {'must_refresh': 0});
      expect(await CloudSyncService().hasOrderReviewRequired(), isFalse);
      await db.insert('cloud_order_state', {
        'cloud_id': 'other',
        'snapshot_json': '{}',
        'conflict': 'conflict',
      });
      expect(await CloudSyncService().hasOrderReviewRequired(), isTrue);
    },
  );
}
