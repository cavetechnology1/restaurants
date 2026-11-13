import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final emulator = Platform.environment['FIRESTORE_EMULATOR_HOST'];
  final functions = Platform.environment['CAVE_SHOPS_FUNCTIONS_DIR'];
  test(
    'POS sends embedded and separate dues through real v2 callable after lost responses',
    () async {
      final temp = await Directory.systemTemp.createTemp('pos_wire_emulator_');
      final previous = PathProviderPlatform.instance;
      final proc = await Process.start('node', [
        'test/fixtures/pos_v2_bridge.cjs',
      ]);
      final errors = <String>[];
      final errorSub = proc.stderr.transform(utf8.decoder).listen(errors.add);
      final lines = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final stream = StreamIterator<String>(lines);
      expect(await stream.moveNext(), true, reason: 'bridge failed: $errors');
      final port = int.parse(stream.current);
      Future<dynamic> callBridge(
        String route,
        Map<String, dynamic> body,
      ) async {
        final result = await Process.run('curl', [
          '--silent',
          '--show-error',
          '--fail',
          '--header',
          'Content-Type: application/json',
          '--data-binary',
          jsonEncode(body),
          'http://127.0.0.1:$port/$route',
        ]);
        if (result.exitCode != 0) {
          throw StateError('synthetic bridge: ${result.stderr}');
        }
        return (jsonDecode(result.stdout as String) as Map)['result'];
      }

      try {
        PathProviderPlatform.instance = _Paths(temp.path);
        await AppDatabase.instance.init();
        final prefs = PreferencesService();
        await prefs.ensureTable();
        await prefs.setString('cloud_sync_shop_id', 'demo-wire-shop');
        await prefs.setString('pos_installation_id', 'demo-wire-installation');
        await prefs.setString(
          'cloud_sync_token_expiry',
          DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
        );
        final encoded = base64Url
            .encode(utf8.encode(jsonEncode({'user_id': 'demo-wire-owner'})))
            .replaceAll('=', '');
        FlutterSecureStorage.setMockInitialValues({
          'cloud_sync_id_token': 'header.$encoded.signature',
        });
        final db = AppDatabase.instance.db;
        final customer = await db.insert('customers', {
          'name': 'Synthetic customer',
          'cloud_id': 'demo-wire-customer',
          'sync_status': 'synced',
        });
        final productId = await db.insert('products', {
          'name': 'Synthetic',
          'sku': 'WIRE',
          'barcode': '',
          'cloud_id': 'demo-wire-product',
          'sell_price': 10.0,
          'cost_price': 2.0,
        });
        final product = ProductEntity.fromMap(
          (await db.query(
            'products',
            where: 'id=?',
            whereArgs: [productId],
          )).single,
        );
        final service = OrderService(), cloud = CloudSyncService();
        final order = await service.createOrder(
          items: [CartItem(product: product, qty: 1, unitPrice: 10)],
          userId: 1,
          customerId: customer,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 0,
          paymentMethod: 'due',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        final firstPayment = await service.recordDuePayment(
          orderId: order.id,
          amount: 3,
          method: 'cash',
          userId: 1,
        );
        var loseOrder = true, losePayment = true;
        Future<http.Response> handler(http.Request req) async {
          if (req.method == 'GET') {
            if (req.url.path.contains('/deletedOrders/')) {
              return http.Response('{}', 404);
            }
            final doc = await callBridge('read', {
              'orderId': req.url.pathSegments.last,
            });
            if (doc == null) return http.Response('{}', 404);
            return http.Response(
              jsonEncode({
                'fields': encodeFirestoreFields(
                  Map<String, dynamic>.from(doc as Map),
                ),
              }),
              200,
            );
          }
          final name = req.url.pathSegments.last,
              data = (jsonDecode(req.body) as Map)['data'];
          final result = await callBridge('call', {'name': name, 'data': data});
          if (name == 'createCapacityOrder' && loseOrder) {
            loseOrder = false;
            throw http.ClientException('synthetic lost order response');
          }
          if (name == 'recordOrderPayment' && losePayment) {
            losePayment = false;
            throw http.ClientException('synthetic lost payment response');
          }
          return http.Response(jsonEncode({'result': result}), 200);
        }

        final items = await service.getItems(order.id);
        Future<CloudSyncResult> sendOrder() => http.runWithClient(
          () => cloud.pushOrderToCloud(order, items),
          () => MockClient(handler),
        );
        expect((await sendOrder()).success, false);
        expect(
          (await db.query(
            'orders',
            where: 'id=?',
            whereArgs: [order.id],
          )).single['sync_status'],
          'pending',
        );
        expect(
          (await db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [firstPayment],
          )).single['sync_status'],
          'pending',
        );
        await AppDatabase.instance.close();
        await AppDatabase.instance.init();
        expect((await sendOrder()).success, true);
        expect(
          (await AppDatabase.instance.db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [firstPayment],
          )).single['sync_status'],
          'synced',
        );
        // A payment already acknowledged within the order cannot be sent as
        // a new separate payment, even if a caller invokes the sender directly.
        expect(
          await http.runWithClient(
            () => cloud.pushDuePaymentToCloud(
              orderId: order.id,
              localPaymentId: firstPayment,
              amount: 3,
              method: 'cash',
              userId: 1,
            ),
            () => MockClient(handler),
          ),
          false,
        );
        final secondPayment = await service.recordDuePayment(
          orderId: order.id,
          amount: 2,
          method: 'cash',
          userId: 1,
        );
        Future<bool> sendPayment() => http.runWithClient(
          () => cloud.pushDuePaymentToCloud(
            orderId: order.id,
            localPaymentId: secondPayment,
            amount: 2,
            method: 'cash',
            userId: 1,
          ),
          () => MockClient(handler),
        );
        expect(await sendPayment(), false);
        final thirdPayment = await service.recordDuePayment(
          orderId: order.id,
          amount: 1,
          method: 'cash',
          userId: 1,
        );
        expect(await sendPayment(), true);
        expect(
          await http.runWithClient(
            () => cloud.pushDuePaymentToCloud(
              orderId: order.id,
              localPaymentId: thirdPayment,
              amount: 1,
              method: 'cash',
              userId: 1,
            ),
            () => MockClient(handler),
          ),
          true,
        );
        final saved = Map<String, dynamic>.from(
          await callBridge('read', {'orderId': order.cloudId}) as Map,
        );
        expect(saved['paidAmount'], 6);
        expect(saved['dueAmount'], 4);
        expect(saved['payments'], hasLength(3));
        final laterOrder = await service.createOrder(
          items: [CartItem(product: product, qty: 1, unitPrice: 10)],
          userId: 1,
          customerId: customer,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 0,
          paymentMethod: 'due',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        final laterItems = await service.getItems(laterOrder.id);
        loseOrder = true;
        Future<CloudSyncResult> sendLater() => http.runWithClient(
          () => cloud.pushOrderToCloud(laterOrder, laterItems),
          () => MockClient(handler),
        );
        expect((await sendLater()).success, false);
        final appended = await service.recordDuePayment(
          orderId: laterOrder.id,
          amount: 2,
          method: 'cash',
          userId: 1,
        );
        expect((await sendLater()).success, true);
        expect(
          (await AppDatabase.instance.db.query(
            'due_payments',
            where: 'id=?',
            whereArgs: [appended],
          )).single['sync_status'],
          'pending',
        );
        expect(
          await http.runWithClient(
            () => cloud.pushDuePaymentToCloud(
              orderId: laterOrder.id,
              localPaymentId: appended,
              amount: 2,
              method: 'cash',
              userId: 1,
            ),
            () => MockClient(handler),
          ),
          true,
        );
        final later = Map<String, dynamic>.from(
          await callBridge('read', {'orderId': laterOrder.cloudId}) as Map,
        );
        expect(later['paidAmount'], 2);
        expect(later['dueAmount'], 8);
        expect(later['payments'], hasLength(1));
        final otherOrder = await service.createOrder(
          items: [CartItem(product: product, qty: 1, unitPrice: 10)],
          userId: 1,
          customerId: customer,
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 0,
          paymentMethod: 'due',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        final otherItems = await service.getItems(otherOrder.id);
        loseOrder = true;
        Future<CloudSyncResult> sendOther() => http.runWithClient(
          () => cloud.pushOrderToCloud(otherOrder, otherItems),
          () => MockClient(handler),
        );
        expect((await sendOther()).success, false);
        final paidAt =
            DateTime.fromMillisecondsSinceEpoch(
              DateTime.now().millisecondsSinceEpoch,
              isUtc: true,
            ).toIso8601String();
        final externalPayload = jsonEncode({
          'orderId': otherOrder.cloudId,
          'paymentId': 'other-device-payment',
          'amount': 2,
          'method': 'cash',
          'paidAt': paidAt,
          'cashierLocalId': 1,
          'expectedActorUid': 'demo-wire-owner',
          'expectedCustomerId': 'demo-wire-customer',
          'rejectOverpayment': true,
        });
        await callBridge('call', {
          'name': 'recordOrderPayment',
          'data': {
            'idempotencyProtocol': 'exact-wire-v2',
            'payload': externalPayload,
          },
        });
        expect((await sendOther()).success, true);
        expect(
          (await AppDatabase.instance.db.query(
            'cloud_order_state',
            where: 'order_id=?',
            whereArgs: [otherOrder.id],
          )).single['conflict'],
          'ORDER_RECONCILIATION_REQUIRED',
        );
        await expectLater(
          service.recordDuePayment(
            orderId: otherOrder.id,
            amount: 1,
            method: 'cash',
            userId: 1,
          ),
          throwsStateError,
        );
      } finally {
        await AppDatabase.instance.close();
        PathProviderPlatform.instance = previous;
        proc.kill();
        await proc.exitCode;
        await stream.cancel();
        await errorSub.cancel();
        await temp.delete(recursive: true);
      }
    },
    skip:
        emulator == null || functions == null
            ? 'requires local Firestore emulator and Shops source'
            : false,
  );
}
