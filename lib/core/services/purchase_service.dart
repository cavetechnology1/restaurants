import 'product_service.dart';
import 'inventory_ledger.dart';
import 'dart:convert';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/expense_service.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show DatabaseExecutor;

/// A purchase kept on this computer (see AppDatabase.purchasesTableSql).
class LocalPurchase {
  const LocalPurchase({
    required this.id,
    required this.cloudId,
    required this.status,
    required this.items,
    required this.createdAt,
    this.supplierName = '',
    this.supplierPhone = '',
    this.branchId,
    this.total = 0,
    this.note = '',
    this.source = 'desktop',
    this.receivedAt,
    this.syncStatus = 'pending',
    this.currencyCode,
    this.currencyDecimalPlaces,
    this.shopId,
    this.actorUid,
    this.inventoryMode,
  });

  final int id;
  final String cloudId;
  final String status;
  final List<PurchaseItem> items;
  final DateTime createdAt;
  final String supplierName;
  final String supplierPhone;
  final String? branchId;
  final double total;
  final String note;
  final String source;
  final DateTime? receivedAt;
  final String syncStatus;
  final String? currencyCode, shopId, actorUid, inventoryMode;
  final int? currencyDecimalPlaces;

  factory LocalPurchase.fromMap(Map<String, Object?> m) => LocalPurchase(
    id: m['id'] as int,
    cloudId: m['cloud_id'] as String,
    status: m['status'] as String? ?? 'ordered',
    items: [
      for (final it in jsonDecode(m['items'] as String? ?? '[]') as List)
        PurchaseItem.fromMap(Map<String, dynamic>.from(it as Map)),
    ],
    createdAt: DateTime.parse(m['created_at'] as String),
    supplierName: m['supplier_name'] as String? ?? '',
    supplierPhone: m['supplier_phone'] as String? ?? '',
    branchId: m['branch_id'] as String?,
    total: (m['total'] as num?)?.toDouble() ?? 0,
    note: m['note'] as String? ?? '',
    source: m['source'] as String? ?? 'desktop',
    receivedAt:
        m['received_at'] == null
            ? null
            : DateTime.parse(m['received_at'] as String),
    syncStatus: m['sync_status'] as String? ?? 'pending',
    currencyCode: m['currency_code'] as String?,
    currencyDecimalPlaces: m['currency_decimal_places'] as int?,
    shopId: m['shop_id'] as String?,
    actorUid: m['actor_uid'] as String?,
    inventoryMode: m['inventory_mode'] as String?,
  );
}

/// Purchases on this computer: orders to suppliers and stock received.
/// Receiving adds to the stock here right away (works offline); the sync
/// then adds it online, once (see CloudSyncPurchases).
class PurchaseService {
  final _db = AppDatabase.instance;

  static String _now() => DateTime.now().toIso8601String();

  Future<Map<String, Object?>> _context({
    int? id,
    String? branchId,
    String? currencyCode,
  }) async {
    final shop = (await _db.db.query('shop_profile', where: 'id=1')).single;
    final base = shop['base_currency'] as String;
    final selected = await ThisBranch.load();
    final branchMode = await StockPerBranch.enabled();
    if (id != null) {
      final row =
          (await _db.db.query(
            'purchases',
            where: 'id=?',
            whereArgs: [id],
          )).single;
      if (row['currency_code'] == null ||
          row['currency_decimal_places'] == null ||
          row['inventory_mode'] == null ||
          row['currency_code'] != base ||
          (row['inventory_mode'] == 'branch') != branchMode ||
          (branchMode &&
              (row['branch_id'] == null || row['branch_id'] != selected?.id))) {
        throw StateError('PURCHASE_RECONCILIATION_REQUIRED');
      }
      return {
        for (final key in [
          'branch_id',
          'currency_code',
          'currency_decimal_places',
          'shop_id',
          'actor_uid',
          'inventory_mode',
        ])
          key: row[key],
      };
    }
    if ((currencyCode != null && currencyCode != base) ||
        (branchMode &&
            (selected == null ||
                (branchId != null && branchId != selected.id)))) {
      throw StateError('PURCHASE_RECONCILIATION_REQUIRED');
    }
    final currencies = await _db.db.query(
      'currencies',
      where: 'code=?',
      whereArgs: [base],
    );
    final cloud = CloudSyncService();
    return {
      'currency_code': base,
      'currency_decimal_places':
          currencies.firstOrNull?['decimal_places'] ??
          currencyPreset(base)?.decimalPlaces ??
          2,
      'shop_id': await cloud.getLinkedShopId(),
      'actor_uid': await cloud.cachedCloudActorForIntent(),
      'inventory_mode': branchMode ? 'branch' : 'global',
      'branch_id': branchMode ? (branchId ?? selected?.id) : null,
    };
  }

  Future<void> _validateItems(
    DatabaseExecutor tx,
    List<PurchaseItem> items,
    String currency,
  ) async {
    if (items.isEmpty ||
        items.any(
          (item) =>
              !item.qty.isFinite ||
              item.qty <= 0 ||
              !item.unitCost.isFinite ||
              item.unitCost < 0,
        )) {
      throw ArgumentError('Invalid purchase items');
    }
    for (final item in items) {
      final rows = await tx.query(
        'products',
        where: item.localId != null ? 'id=?' : 'cloud_id=?',
        whereArgs: [item.localId ?? item.productId],
      );
      if (rows.isEmpty || rows.single['currency_code'] != currency) {
        throw StateError('PURCHASE_PRODUCT_CURRENCY_RECONCILIATION_REQUIRED');
      }
    }
  }

  Future<List<LocalPurchase>> list() async {
    final rows = await _db.db.query(
      'purchases',
      orderBy: 'created_at DESC, id DESC',
      limit: 300,
    );
    return rows.map(LocalPurchase.fromMap).toList();
  }

  Future<LocalPurchase?> byId(int id) async {
    final rows = await _db.db.query(
      'purchases',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : LocalPurchase.fromMap(rows.first);
  }

  /// Supplier names (and phones) used before, for suggestions.
  Future<List<({String name, String phone})>> suppliers() async {
    final rows = await _db.db.rawQuery(
      "SELECT supplier_name, supplier_phone FROM purchases "
      "WHERE supplier_name != '' GROUP BY supplier_name "
      'ORDER BY MAX(created_at) DESC',
    );
    return [
      for (final r in rows)
        (
          name: r['supplier_name'] as String,
          phone: r['supplier_phone'] as String? ?? '',
        ),
    ];
  }

  Map<String, Object?> _values({
    required String supplierName,
    required String supplierPhone,
    required List<PurchaseItem> items,
    required String note,
    String? branchId,
  }) {
    final clean = cleanPurchaseItems(items);
    return {
      'supplier_name': supplierName.trim(),
      'supplier_phone': supplierPhone.trim(),
      'branch_id': branchId,
      'items': jsonEncode([for (final it in clean) it.toLocalMap()]),
      'total': purchaseTotal(clean),
      'note': note.trim(),
      'sync_status': 'pending',
    };
  }

  /// Adds or edits ([id]) an order. Returns its id.
  Future<int> saveOrder({
    int? id,
    required String supplierName,
    String supplierPhone = '',
    required List<PurchaseItem> items,
    String note = '',
    String? branchId,
    String? currencyCode,
  }) async {
    final context = await _context(
      id: id,
      branchId: branchId,
      currencyCode: currencyCode,
    );
    final values = _values(
      supplierName: supplierName,
      supplierPhone: supplierPhone,
      items: items,
      note: note,
      branchId: branchId,
    );
    values.addAll(context);
    values['total'] = purchaseTotal(
      cleanPurchaseItems(items),
      decimalPlaces: context['currency_decimal_places'] as int,
    );
    await _validateItems(
      _db.db,
      cleanPurchaseItems(items),
      context['currency_code'] as String,
    );
    if (id != null) {
      await _db.db.update(
        'purchases',
        values,
        where: "id = ? AND status = 'ordered'",
        whereArgs: [id],
      );
      return id;
    }
    return _db.db.insert('purchases', {
      ...values,
      'cloud_id': ExpenseService.newCloudId(),
      'status': 'ordered',
      'created_at': _now(),
    });
  }

  Future<void> cancel(int id) => _db.db.update(
    'purchases',
    {'status': 'cancelled', 'sync_status': 'pending'},
    where: "id = ? AND status = 'ordered'",
    whereArgs: [id],
  );

  /// Receives an order ([id]) or stock that came without one: adds each
  /// line to the stock here and makes its unit cost the product's cost.
  /// Returns the purchase id, or null when [id] isn't waiting any more.
  Future<int?> receive({
    int? actorId,
    int? id,
    String supplierName = '',
    String supplierPhone = '',
    required List<PurchaseItem> items,
    String note = '',
    String? branchId,
    String? currencyCode,
  }) async {
    if (id != null && (await byId(id))?.status != 'ordered') return null;
    final context = await _context(
      id: id,
      branchId: branchId,
      currencyCode: currencyCode,
    );
    final receiptReference =
        id == null ? ExpenseService.newCloudId() : (await byId(id))!.cloudId;
    final received = await _db.db.transaction<int?>((txn) async {
      if (id != null) {
        final rows = await txn.query(
          'purchases',
          columns: ['status'],
          where: 'id = ?',
          whereArgs: [id],
        );
        if (rows.isEmpty || rows.first['status'] != 'ordered') return null;
      }
      final clean = cleanPurchaseItems(items);
      await _validateItems(txn, clean, context['currency_code'] as String);
      await InventoryLedger.begin(
        txn,
        kind: 'receipt',
        reason: note.trim().isEmpty ? 'purchase_received' : note.trim(),
        actorId: actorId,
        reference: receiptReference,
        branchId: context['branch_id'] as String?,
        shopId: context['shop_id'] as String?,
      );
      final resolved = <PurchaseItem>[];
      for (final it in clean) {
        // A line from an online order knows the product by its cloud id.
        var localId = it.localId;
        if (localId == null && it.productId.isNotEmpty) {
          final p = await txn.query(
            'products',
            columns: ['id'],
            where: 'cloud_id = ?',
            whereArgs: [it.productId],
            limit: 1,
          );
          localId = p.isEmpty ? null : p.first['id'] as int;
        }
        var cloudId = it.productId;
        if (localId != null) {
          final p = await txn.query(
            'products',
            columns: ['cloud_id'],
            where: 'id = ?',
            whereArgs: [localId],
            limit: 1,
          );
          if (cloudId.isEmpty && p.isNotEmpty) {
            cloudId = p.first['cloud_id'] as String? ?? '';
          }
          await txn.rawUpdate(
            'UPDATE products SET stock_qty = stock_qty + ?'
            '${it.unitCost > 0 ? ', cost_price = ?' : ''} WHERE id = ?',
            [it.qty, if (it.unitCost > 0) it.unitCost, localId],
          );
        }
        resolved.add(
          PurchaseItem(
            productId: cloudId,
            name: it.name,
            qty: it.qty,
            unitCost: it.unitCost,
            localId: localId,
          ),
        );
      }
      final values = {
        'items': jsonEncode([for (final it in resolved) it.toLocalMap()]),
        'total': purchaseTotal(
          resolved,
          decimalPlaces: context['currency_decimal_places'] as int,
        ),
        'status': 'received',
        'received_at': _now(),
        'sync_status': 'pending',
      };
      if (id != null) {
        await txn.update('purchases', values, where: 'id = ?', whereArgs: [id]);
        await InventoryLedger.end(txn);
        return id;
      }
      await InventoryLedger.end(txn);
      return txn.insert('purchases', {
        ..._values(
          supplierName: supplierName,
          supplierPhone: supplierPhone,
          items: resolved,
          note: note,
          branchId: branchId,
        ),
        ...values,
        ...context,
        'cloud_id': receiptReference,
        'created_at': _now(),
      });
    });
    if (received != null) ProductService.invalidateGlobalCache();
    return received;
  }
}
