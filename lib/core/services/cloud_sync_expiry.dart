part of 'legacy_shops_protocol.dart';

const expiryBatchPendingPrefix = 'expiry_batch_attempt_';
const expiryBatchReceiptPrefix = 'expiry_batch_receipt_';
final Map<String, Future<bool>> _expiryBatchInFlight = {};
bool _expiryId(Object? value) =>
    value is String &&
    value.isNotEmpty &&
    value.length <= 200 &&
    !value.contains('/') &&
    value != '.' &&
    value != '..';
bool _expiryQuantity(Object? value) =>
    value is num &&
    value.isFinite &&
    value.abs() <= 1e9 &&
    (value * 1000 - (value * 1000).round()).abs() < 1e-6;
bool _expiryDay(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
  final date = DateTime.tryParse(value);
  return date != null &&
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}' ==
          value;
}

class PendingExpiryBatch {
  const PendingExpiryBatch({
    required this.operationId,
    required this.actorUid,
    required this.shopId,
    required this.productId,
    required this.lot,
    required this.quantity,
    required this.expiresAt,
    required this.inventoryMode,
    this.branchId,
    this.error,
  });
  final String operationId,
      actorUid,
      shopId,
      productId,
      lot,
      expiresAt,
      inventoryMode;
  final double quantity;
  final String? branchId, error;
  Map<String, dynamic> get _payload => {
    'shopId': shopId,
    'productId': productId,
    'lot': lot,
    'quantity': quantity,
    'expiresAt': expiresAt,
    'operationId': operationId,
    'expectedActorUid': actorUid,
    if (branchId != null) 'branchId': branchId,
  };
  Map<String, dynamic> _record({String? error}) => {
    'version': 1,
    'inventoryMode': inventoryMode,
    'payload': _payload,
    'error': error ?? this.error,
  };
  factory PendingExpiryBatch._decode(String raw) {
    final record = jsonDecode(raw);
    final p = record is Map ? record['payload'] : null;
    if (record is! Map ||
        record['version'] != 1 ||
        p is! Map ||
        !_expiryId(p['shopId']) ||
        !_expiryId(p['productId']) ||
        !_expiryId(p['expectedActorUid']) ||
        (p['expectedActorUid'] as String).length > 128 ||
        !_expiryQuantity(p['quantity']) ||
        (p['quantity'] as num) <= 0 ||
        p['lot'] is! String ||
        (p['lot'] as String).length > 40 ||
        p['expiresAt'] is! String ||
        !_expiryDay(p['expiresAt'] as String) ||
        p['operationId'] is! String ||
        !RegExp(
          r'^[A-Za-z0-9_.:-]{8,100}$',
        ).hasMatch(p['operationId'] as String) ||
        !['global', 'branch'].contains(record['inventoryMode']) ||
        (record['inventoryMode'] == 'branch'
            ? !_expiryId(p['branchId'])
            : p['branchId'] != null)) {
      throw StateError('STOCK_RECONCILIATION_REQUIRED');
    }
    return PendingExpiryBatch(
      operationId: p['operationId'] as String,
      actorUid: p['expectedActorUid'] as String,
      shopId: p['shopId'] as String,
      productId: p['productId'] as String,
      lot: p['lot'] as String,
      quantity: (p['quantity'] as num).toDouble(),
      expiresAt: p['expiresAt'] as String,
      inventoryMode: record['inventoryMode'] as String,
      branchId: p['branchId'] as String?,
      error: record['error'] as String?,
    );
  }
}

void _verifyExpiryReceipt(
  PendingExpiryBatch intent,
  Map<String, dynamic> result,
) {
  final batch = result['batch'];
  final quantity = result['quantity'],
      stock = result['stockQuantity'],
      revision = result['stockRevision'];
  if (result['operationId'] != intent.operationId ||
      result['productId'] != intent.productId ||
      !_expiryQuantity(quantity) ||
      MoneyPrecision(3).units((quantity as num).toDouble()) !=
          MoneyPrecision(3).units(intent.quantity) ||
      !_expiryQuantity(stock) ||
      revision is! int ||
      revision < 1 ||
      revision > 9007199254740991 ||
      (result['alreadyApplied'] != null && result['alreadyApplied'] is! bool) ||
      batch is! Map ||
      !_expiryId(batch['id']) ||
      batch['lot'] != intent.lot ||
      batch['expiresAt'] != intent.expiresAt ||
      !_expiryQuantity(batch['qty']) ||
      MoneyPrecision(3).units((batch['qty'] as num).toDouble()) !=
          MoneyPrecision(3).units(intent.quantity)) {
    throw StateError('STOCK_RECONCILIATION_REQUIRED');
  }
  final map = result['branchStock'];
  if (intent.branchId != null) {
    if (map is! Map ||
        !map.values.every(_expiryQuantity) ||
        !_expiryQuantity(map[intent.branchId]) ||
        map.values.fold<int>(
              0,
              (sum, value) =>
                  sum + MoneyPrecision(3).units((value as num).toDouble()),
            ) !=
            MoneyPrecision(3).units((stock as num).toDouble())) {
      throw StateError('STOCK_RECONCILIATION_REQUIRED');
    }
  } else if (map != null && (map is! Map || map.isNotEmpty)) {
    throw StateError('STOCK_RECONCILIATION_REQUIRED');
  }
}

/// A product with its batches, for the Expiry screen.
class ExpiryProduct {
  const ExpiryProduct({
    required this.id,
    required this.name,
    required this.stock,
    required this.batches,
  });
  final String id;
  final String name;
  final double stock;
  final List<dynamic> batches;
}

/// Expiry dates and batches live on the shop's products in the cloud
/// (product.batches, as on the web and phone), so this screen needs the
/// till linked and online.
extension CloudSyncExpiry on LegacyShopsProtocol {
  Future<List<ExpiryProduct>?> fetchExpiryProducts({
    required bool arabic,
  }) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return null;
    try {
      final docs = await _runQuery({
        'from': [
          {'collectionId': 'products'},
        ],
        'where': LegacyShopsProtocol._whereEquals('shopId', shopId),
      }, token: token);
      return [
        for (final d in docs)
          () {
            final f = decodeFirestoreFields(
              d['fields'] as Map<String, dynamic>?,
            );
            final t = f['translations'];
            String? pick(String l) =>
                t is Map && t[l] is Map
                    ? (t[l] as Map)['name'] as String?
                    : null;
            final name =
                (arabic
                    ? pick('ar') ?? pick('en')
                    : pick('en') ?? pick('ar')) ??
                '${f['name'] ?? ''}';
            return ExpiryProduct(
              id: (d['name'] as String).split('/').last,
              name: name,
              stock: (f['stockQuantity'] as num?)?.toDouble() ?? 0,
              batches: (f['batches'] as List?) ?? const [],
            );
          }(),
      ];
    } catch (_) {
      return null;
    }
  }

  /// Receiving is cloud-only; the local till's stock is never adjusted here.
  /// A saved operation remains immutable until its canonical receipt is verified.
  Future<bool> receiveBatch({
    required String productId,
    required String lot,
    required double qty,
    required String expiresAt,
  }) async {
    try {
      final scope = await _expiryScope();
      if (!_expiryId(productId) ||
          !_expiryQuantity(qty) ||
          qty <= 0 ||
          lot.trim().length > 40 ||
          !_expiryDay(expiresAt)) {
        throw StateError('STOCK_RECONCILIATION_REQUIRED');
      }
      final intent = await _db.db.transaction((tx) async {
        final rows = await tx.query(
          'app_settings',
          where: 'substr(key,1,?)=?',
          whereArgs: [
            expiryBatchPendingPrefix.length,
            expiryBatchPendingPrefix,
          ],
        );
        for (final row in rows) {
          final saved = PendingExpiryBatch._decode(row['value'] as String);
          if (saved.actorUid != scope.uid ||
              saved.shopId != scope.shopId ||
              saved.productId != productId ||
              saved.lot != lot.trim() ||
              saved.quantity != MoneyPrecision(3).round(qty) ||
              saved.expiresAt != expiresAt ||
              saved.branchId != scope.branchId ||
              saved.inventoryMode != scope.mode) {
            throw StateError('STOCK_RECONCILIATION_REQUIRED');
          }
          return saved;
        }
        final created = PendingExpiryBatch(
          operationId: 'pos_batch_${const Uuid().v4()}',
          actorUid: scope.uid,
          shopId: scope.shopId,
          productId: productId,
          lot: lot.trim(),
          quantity: MoneyPrecision(3).round(qty),
          expiresAt: expiresAt,
          branchId: scope.branchId,
          inventoryMode: scope.mode,
        );
        await tx.insert('app_settings', {
          'key': '$expiryBatchPendingPrefix${created.operationId}',
          'value': jsonEncode(created._record()),
        });
        return created;
      });
      return await _sendExpiryBatch(intent);
    } catch (_) {
      await _expiryError('STOCK_RECONCILIATION_REQUIRED');
      return false;
    }
  }

  Future<List<PendingExpiryBatch>> pendingExpiryBatches() async {
    final token = await _getValidToken();
    final uid = token == null ? null : LegacyShopsProtocol.uidFromIdToken(token);
    final shop = await getLinkedShopId();
    if (uid == null || shop == null) return const [];
    final rows = await _expiryRows();
    return [
      for (final row in rows)
        if (PendingExpiryBatch._decode(row['value'] as String) case final saved)
          if (saved.actorUid == uid && saved.shopId == shop) saved,
    ];
  }

  Future<bool> retryExpiryBatch(String operationId) async {
    try {
      final rows = await _db.db.query(
        'app_settings',
        where: 'key=?',
        whereArgs: ['$expiryBatchPendingPrefix$operationId'],
      );
      if (rows.isEmpty) return false;
      final saved = PendingExpiryBatch._decode(rows.single['value'] as String);
      if (saved.operationId != operationId) {
        throw StateError('STOCK_RECONCILIATION_REQUIRED');
      }
      return await _sendExpiryBatch(saved);
    } catch (_) {
      await _expiryError('STOCK_RECONCILIATION_REQUIRED');
      return false;
    }
  }

  Future<CloudSyncResult> retryPendingExpiryBatches() async {
    final failures = <String, String>{};
    var count = 0;
    try {
      final rows = await _expiryRows();
      for (final row in rows) {
        final saved = PendingExpiryBatch._decode(row['value'] as String);
        if (saved.error == 'STOCK_RECONCILIATION_REQUIRED' ||
            !await _sendExpiryBatch(saved)) {
          failures[saved.operationId] = 'STOCK_RECONCILIATION_REQUIRED';
        } else {
          count++;
        }
      }
      return CloudSyncResult(
        success: failures.isEmpty,
        count: count,
        pendingCount: (await _expiryRows()).length,
        failures: failures,
        error: failures.isEmpty ? null : 'STOCK_RECONCILIATION_REQUIRED',
      );
    } catch (_) {
      await _expiryError('STOCK_RECONCILIATION_REQUIRED');
      return CloudSyncResult(
        success: false,
        count: count,
        error: 'STOCK_RECONCILIATION_REQUIRED',
        failures: failures,
        pendingCount: await _expiryPendingCount(),
      );
    }
  }

  Future<int> _expiryPendingCount() async {
    try {
      return (await _expiryRows()).length;
    } catch (_) {
      return 1;
    }
  }

  Future<List<Map<String, Object?>>> _expiryRows() => _db.db.query(
    'app_settings',
    where: 'substr(key,1,?)=?',
    whereArgs: [expiryBatchPendingPrefix.length, expiryBatchPendingPrefix],
  );

  Future<({String uid, String shopId, String? branchId, String mode})>
  _expiryScope({bool requireBranch = true}) async {
    final token = await _getValidToken();
    final uid = token == null ? null : LegacyShopsProtocol.uidFromIdToken(token);
    if (uid == null || !_expiryId(uid) || uid.length > 128) {
      throw StateError('ACCOUNT_CHANGED');
    }
    final settings = await _db.db.query(
      'app_settings',
      where: 'key IN (?,?,?)',
      whereArgs: [LegacyShopsProtocol._kShopId, 'stock_per_branch', 'this_branch'],
    );
    final values = {
      for (final row in settings) row['key'] as String: row['value'] as String,
    };
    final shopId = values[LegacyShopsProtocol._kShopId];
    if (shopId == null || !_expiryId(shopId)) {
      throw StateError('ACCOUNT_CHANGED');
    }
    final branchMode = values['stock_per_branch'] == '1';
    String? branchId;
    if (branchMode && requireBranch) {
      final branch = jsonDecode(values['this_branch'] ?? '{}');
      if (branch is! Map ||
          !_expiryId(branch['id']) ||
          branch['isActive'] == false) {
        throw StateError('STOCK_RECONCILIATION_REQUIRED');
      }
      branchId = branch['id'] as String;
    }
    return (
      uid: uid,
      shopId: shopId,
      branchId: branchId,
      mode: branchMode ? 'branch' : 'global',
    );
  }

  Future<void> _assertExpiryScope(PendingExpiryBatch intent) async {
    final current = await _expiryScope(requireBranch: false);
    if (current.uid != intent.actorUid || current.shopId != intent.shopId) {
      throw StateError('ACCOUNT_CHANGED');
    }
  }

  Future<void> _expiryError(String value) async {
    try {
      await _prefs.setString('cloud_expiry_sync_error', value);
    } catch (_) {
      /* No network fallback on local storage failure. */
    }
  }

  Future<bool> _sendExpiryBatch(PendingExpiryBatch intent) {
    final key = '${intent.actorUid}:${intent.operationId}';
    final running = _expiryBatchInFlight[key];
    if (running != null) return running;
    final task = _dispatchExpiryBatch(intent);
    _expiryBatchInFlight[key] = task;
    unawaited(
      task
          .whenComplete(() {
            if (identical(_expiryBatchInFlight[key], task)) {
              _expiryBatchInFlight.remove(key);
            }
          })
          .catchError((_) => false),
    );
    return task;
  }

  Future<bool> _dispatchExpiryBatch(PendingExpiryBatch intent) async {
    final key = '$expiryBatchPendingPrefix${intent.operationId}';
    try {
      await _assertExpiryScope(intent);
      final result = await _callFunction('receiveStockBatch', intent._payload);
      await _assertExpiryScope(intent);
      _verifyExpiryReceipt(intent, result);
      await _db.db.transaction((tx) async {
        final rows = await tx.query(
          'app_settings',
          where: 'key=?',
          whereArgs: [key],
        );
        if (rows.isEmpty) return;
        final saved = PendingExpiryBatch._decode(
          rows.single['value'] as String,
        );
        if (jsonEncode(saved._payload) != jsonEncode(intent._payload) ||
            saved.inventoryMode != intent.inventoryMode) {
          throw StateError('STOCK_RECONCILIATION_REQUIRED');
        }
        final receiptKey = '$expiryBatchReceiptPrefix${intent.operationId}';
        final prior = await tx.query(
          'app_settings',
          where: 'key=?',
          whereArgs: [receiptKey],
        );
        if (prior.isEmpty) {
          await tx.insert('app_settings', {
            'key': receiptKey,
            'value': jsonEncode({
              ...intent._record(),
              'status': 'applied',
              'receipt': result,
              'acknowledgedAt': DateTime.now().toUtc().toIso8601String(),
            }),
          });
        }
        await tx.delete('app_settings', where: 'key=?', whereArgs: [key]);
      });
      await _expiryError('');
      // The receipt is authoritative. A failed read refresh must never turn
      // that acknowledgement into another receiving attempt or local delta.
      try {
        await syncProductsFromCloud();
      } catch (_) {
        /* Normal sync can refresh later. */
      }
      return true;
    } catch (error) {
      final code =
          error is CloudUnreachable ||
                  error is http.ClientException ||
                  error is SocketException ||
                  error is TimeoutException
              ? 'NETWORK_UNAVAILABLE'
              : 'STOCK_RECONCILIATION_REQUIRED';
      try {
        await _db.db.transaction((tx) async {
          final rows = await tx.query(
            'app_settings',
            where: 'key=?',
            whereArgs: [key],
          );
          if (rows.isEmpty) return;
          final saved = PendingExpiryBatch._decode(
            rows.single['value'] as String,
          );
          if (jsonEncode(saved._payload) != jsonEncode(intent._payload)) return;
          await tx.update(
            'app_settings',
            {'value': jsonEncode(saved._record(error: code))},
            where: 'key=?',
            whereArgs: [key],
          );
        });
      } catch (_) {
        /* Keep the last durable receipt if error persistence fails. */
      }
      await _expiryError(code);
      return false;
    }
  }
}
