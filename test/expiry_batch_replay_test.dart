import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/utils/firestore_value.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late CloudSyncService cloud;
  late List<Map<String, dynamic>> sends;
  late Map<String, Map<String, dynamic>> ledger;
  late bool loseReply,
      oldBackend,
      badReceipt,
      switchActorAfterReply,
      refreshFails;
  late int localProduct;
  late double remoteStock;
  late int reads;
  Completer<void>? receiptGate;
  String token(String uid) {
    final body = base64Url
        .encode(utf8.encode(jsonEncode({'user_id': uid})))
        .replaceAll('=', '');
    return 'header.$body.signature';
  }

  void actor(String uid) => FlutterSecureStorage.setMockInitialValues({
    'cloud_sync_id_token': token(uid),
  });
  Future<List<Map<String, Object?>>> pendingRows() =>
      AppDatabase.instance.db.query(
        'app_settings',
        where: 'substr(key,1,?)=?',
        whereArgs: [expiryBatchPendingPrefix.length, expiryBatchPendingPrefix],
      );
  Future<http.Response> server(http.Request req) async {
    if (req.method == 'GET' && req.url.path.contains('/shops/')) {
      return http.Response(jsonEncode({'fields': encodeFirestoreFields({'currencyConfig': {'baseCurrency': 'USD'}})}), 200);
    }

    if (req.url.path.endsWith(':runQuery')) {
      reads++;
      if (refreshFails) throw http.ClientException('synthetic refresh failure');
      final query = (jsonDecode(req.body) as Map)['structuredQuery'] as Map;
      final collection = (query['from'] as List).first['collectionId'];
      return http.Response(
        jsonEncode(
          collection == 'products'
              ? [
                {
                  'document': {
                    'name':
                        'projects/test/databases/(default)/documents/products/product',
                    'fields': encodeFirestoreFields({
                      'shopId': 'shop',
                      'name': 'Product',
                      'sku': 'P',
                      'price': 1.0,
                      'currency': 'USD',
                      'stockQuantity': remoteStock,
                      'batches': ledger.values.map((r) => r['batch']).toList(),
                    }),
                  },
                },
              ]
              : [],
        ),
        200,
      );
    }
    expect(
      req.method,
      'POST',
      reason: 'No direct stock PATCH or product read is permitted',
    );
    expect(req.url.pathSegments.last, 'receiveStockBatch');
    final payload = Map<String, dynamic>.from(
      (jsonDecode(req.body) as Map)['data'] as Map,
    );
    sends.add(payload);
    expect(
      await pendingRows(),
      hasLength(1),
      reason: 'Intent must be durable before the SDK request',
    );
    final bearer =
        req.headers.entries
            .firstWhere((e) => e.key.toLowerCase() == 'authorization')
            .value
            .split(' ')
            .last;
    expect(
      payload['expectedActorUid'],
      CloudSyncService.uidFromIdToken(bearer),
    );
    if (oldBackend) {
      return http.Response('{"error":{"message":"NOT_FOUND"}}', 404);
    }
    final id = payload['operationId'] as String;
    if (!ledger.containsKey(id)) {
      remoteStock += (payload['quantity'] as num).toDouble();
      ledger[id] = {
        'productId': payload['productId'],
        'operationId': id,
        'quantity': payload['quantity'],
        'batch': {
          'id': 'b_$id',
          'lot': payload['lot'],
          'qty': payload['quantity'],
          'expiresAt': payload['expiresAt'],
        },
        'stockQuantity': remoteStock,
        'branchStock':
            payload['branchId'] == null
                ? null
                : {payload['branchId']: remoteStock},
        'stockRevision': ledger.length + 1,
      };
    }
    if (receiptGate != null) {
      await receiptGate!.future;
    }
    if (loseReply) {
      loseReply = false;
      throw http.ClientException('synthetic lost reply');
    }
    if (switchActorAfterReply) {
      switchActorAfterReply = false;
      actor('different-owner');
    }
    return http.Response(
      jsonEncode({
        'result': {
          ...ledger[id]!,
          'alreadyApplied': sends.length > 1,
          if (badReceipt) 'operationId': 'wrong-receipt',
        },
      }),
      200,
    );
  }

  Future<bool> receive({double qty = 0.125, String lot = 'L1'}) =>
      http.runWithClient(
        () => cloud.receiveBatch(
          productId: 'product',
          lot: lot,
          qty: qty,
          expiresAt: '2027-01-15',
        ),
        () => MockClient(server),
      );
  Future<bool> retry(String id) => http.runWithClient(
    () => cloud.retryExpiryBatch(id),
    () => MockClient(server),
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cave_expiry_replay_');
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('cloud_sync_shop_id', 'shop');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    actor('owner');
    await StockPerBranch.save(false);
    await ThisBranch.save(null);
    localProduct = await AppDatabase.instance.db.insert('products', {
      'name': 'Product',
      'sku': 'P',
      'barcode': '',
      'cloud_id': 'product',
      'sell_price': 1,
      'cost_price': 0,
      'stock_qty': 10,
      'sync_status': 'synced',
    });
    cloud = CloudSyncService();
    sends = [];
    ledger = {};
    remoteStock = 10;
    reads = 0;
    loseReply = false;
    oldBackend = false;
    badReceipt = false;
    switchActorAfterReply = false;
    refreshFails = false;
    receiptGate = null;
  });
  tearDown(() async {
    if (receiptGate?.isCompleted == false) {
      receiptGate!.complete();
    }
    await AppDatabase.instance.close();
    await dir.delete(recursive: true);
  });

  test(
    'receives canonically, caches the receipt and refreshes stock without applying a local increment',
    () async {
      expect(await receive(), true);
      expect(sends, hasLength(1));
      expect(ledger, hasLength(1));
      expect(remoteStock, 10.125);
      expect(reads, greaterThan(0));
      expect(await pendingRows(), isEmpty);
      final receipts = await AppDatabase.instance.db.query(
        'app_settings',
        where: 'substr(key,1,?)=?',
        whereArgs: [expiryBatchReceiptPrefix.length, expiryBatchReceiptPrefix],
      );
      expect(receipts, hasLength(1));
      final local =
          (await AppDatabase.instance.db.query(
            'products',
            where: 'id=?',
            whereArgs: [localProduct],
          )).single;
      expect(
        local['stock_qty'],
        10.125,
        reason:
            'Read the authoritative stock, never add the receiving delta twice',
      );
    },
  );
  test(
    'lost reply, restart and background replay retain one exact body and one stock receipt',
    () async {
      loseReply = true;
      expect(await receive(), false);
      final before = sends.single;
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      cloud = CloudSyncService();
      final saved = (await cloud.pendingExpiryBatches()).single;
      expect(saved.quantity, 0.125);
      expect(saved.actorUid, 'owner');
      final result = await http.runWithClient(
        cloud.retryPendingExpiryBatches,
        () => MockClient(server),
      );
      expect(result.success, true);
      expect(result.count, 1);
      expect(result.pendingCount, 0);
      expect(sends.last, before);
      expect(ledger, hasLength(1));
      expect(remoteStock, 10.125);
    },
  );
  test(
    'an uncertain receipt cannot be replaced with changed amount or lot',
    () async {
      loseReply = true;
      expect(await receive(), false);
      expect(await receive(qty: 2, lot: 'different'), false);
      expect(sends, hasLength(1));
      final saved = (await cloud.pendingExpiryBatches()).single;
      expect(saved.quantity, 0.125);
      expect(saved.lot, 'L1');
      expect(await retry(saved.operationId), true);
      expect(remoteStock, 10.125);
    },
  );
  test(
    'completed branch receipt retries its original branch after a till switch',
    () async {
      await StockPerBranch.save(true);
      await ThisBranch.save(const ShopBranch(id: 'branch-A', nameEn: 'A'));
      loseReply = true;
      expect(await receive(), false);
      final saved = (await cloud.pendingExpiryBatches()).single;
      expect(saved.branchId, 'branch-A');
      await ThisBranch.save(const ShopBranch(id: 'branch-B', nameEn: 'B'));
      expect(await retry(saved.operationId), true);
      expect(sends, hasLength(2));
      expect(sends.last['branchId'], 'branch-A');
      expect(remoteStock, 10.125);
    },
  );
  test(
    'missing explicit branch fails before any request or new journal',
    () async {
      await StockPerBranch.save(true);
      expect(await receive(), false);
      expect(sends, isEmpty);
      expect(await pendingRows(), isEmpty);
    },
  );
  test(
    'identity changes cannot dispatch or acknowledge the old actor receipt',
    () async {
      switchActorAfterReply = true;
      expect(await receive(), false);
      expect(await pendingRows(), hasLength(1));
      expect(await cloud.pendingExpiryBatches(), isEmpty);
      final id = sends.single['operationId'] as String;
      expect(await retry(id), false);
      expect(sends, hasLength(1));
      actor('owner');
      expect(await retry(id), true);
      expect(ledger, hasLength(1));
      expect(remoteStock, 10.125);
    },
  );
  test(
    'old backend refuses safely without a raw stock fallback and keeps the original attempt',
    () async {
      oldBackend = true;
      expect(await receive(), false);
      final id = (await cloud.pendingExpiryBatches()).single.operationId;
      expect(await pendingRows(), hasLength(1));
      expect(ledger, isEmpty);
      oldBackend = false;
      expect(await retry(id), true);
      expect(sends.last['operationId'], id);
      expect(remoteStock, 10.125);
    },
  );
  test(
    'malformed acknowledgement retains the original body for a safe retry',
    () async {
      badReceipt = true;
      expect(await receive(), false);
      final id = (await cloud.pendingExpiryBatches()).single.operationId;
      badReceipt = false;
      expect(await retry(id), true);
      expect(ledger, hasLength(1));
      expect(remoteStock, 10.125);
    },
  );
  test('SQLite persistence failure stops before the cloud mutation', () async {
    await AppDatabase.instance.db.execute(
      "CREATE TRIGGER reject_expiry BEFORE INSERT ON app_settings WHEN substr(NEW.key,1,${expiryBatchPendingPrefix.length})='$expiryBatchPendingPrefix' BEGIN SELECT RAISE(ABORT,'synthetic journal failure'); END",
    );
    expect(await receive(), false);
    expect(sends, isEmpty);
    expect(remoteStock, 10);
    expect(await pendingRows(), isEmpty);
  });
  test(
    'read refresh failure keeps a canonical success and durable receipt, not another increment',
    () async {
      refreshFails = true;
      expect(await receive(), true);
      expect(await pendingRows(), isEmpty);
      expect(ledger, hasLength(1));
      expect(remoteStock, 10.125);
      expect(
        await AppDatabase.instance.db.query(
          'app_settings',
          where: 'substr(key,1,?)=?',
          whereArgs: [
            expiryBatchReceiptPrefix.length,
            expiryBatchReceiptPrefix,
          ],
        ),
        hasLength(1),
      );
    },
  );
  test('simultaneous identical retries share one in-flight dispatch', () async {
    receiptGate = Completer<void>();
    final a = receive(), b = receive();
    for (var i = 0; sends.isEmpty && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sends, hasLength(1));
    receiptGate!.complete();
    receiptGate = null;
    expect(await a, true);
    expect(await b, true);
    expect(ledger, hasLength(1));
    expect(remoteStock, 10.125);
  });
  test(
    'completed branch receipt remains ackable after mode change or branch closure',
    () async {
      await StockPerBranch.save(true);
      await ThisBranch.save(const ShopBranch(id: 'branch-A', nameEn: 'A'));
      loseReply = true;
      expect(await receive(), false);
      final saved = (await cloud.pendingExpiryBatches()).single;
      await StockPerBranch.save(false);
      await ThisBranch.save(null);
      expect(await retry(saved.operationId), true);
      expect(sends.last['branchId'], 'branch-A');
      expect(remoteStock, 10.125);
      expect(ledger, hasLength(1));
    },
  );
  test(
    'a new explicit physical batch after success gets a new operation even with identical lot and quantity',
    () async {
      expect(await receive(), true);
      expect(await receive(), true);
      expect(sends.map((p) => p['operationId']).toSet(), hasLength(2));
      expect(ledger, hasLength(2));
      expect(remoteStock, 10.25);
    },
  );
}
