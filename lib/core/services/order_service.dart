import 'order_tender_validation.dart';
import 'local_kitchen_fulfillment.dart';
import 'local_kitchen_cashier.dart';
import 'ingredient_checkout_mode.dart';
import '../models/offered_payment_snapshot.dart';
import 'order_stock_provenance.dart';
import 'ingredient_loyalty_effect.dart';
import 'package:flutter/foundation.dart';
import 'ingredient_sale_request_store.dart';
import 'ingredient_sale_consumption.dart';
import 'restaurant_ingredient_service.dart';
import 'package:cave_restaurants/core/models/restaurant_ingredient.dart';
import 'table_settlement.dart';
import 'inventory_ledger.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:uuid/uuid.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/money.dart';
import 'package:cave_restaurants/core/utils/saved_money.dart'
    show fitsSavedMoneyPrecision;
import 'dart:convert';
import 'package:cave_restaurants/core/utils/firestore_value.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/exact_wire_intent.dart';

class OrderService {
  OrderService()
    : _ingredientConsumptionEnabled = false,
      _beforeIngredientTransaction = null,
      _expectedIngredientCurrency = null,
      _expectedIngredientPlaces = null;

  /// Qualification only. The customer app never opts in until separately reviewed.
  @visibleForTesting
  OrderService.forIngredientQualification({
    Future<void> Function()? beforeIngredientTransaction,
    String? expectedBaseCurrency,
    int? expectedDecimalPlaces,
  }) : _ingredientConsumptionEnabled = true,
       _beforeIngredientTransaction = beforeIngredientTransaction,
       _expectedIngredientCurrency = expectedBaseCurrency,
       _expectedIngredientPlaces = expectedDecimalPlaces;
  final String? _expectedIngredientCurrency;
  final int? _expectedIngredientPlaces;
  final bool _ingredientConsumptionEnabled;
  final Future<void> Function()? _beforeIngredientTransaction;
  final _db = AppDatabase.instance;
  final _uuid = const Uuid();

  String _receiptNumber() =>
      'R-${DateTime.now().millisecondsSinceEpoch}-${_uuid.v4().substring(0, 4).toUpperCase()}';

  // Intent preconditions only: no cached value authenticates the actor.
  // A missing or changing context leaves an unbound record for review.
  Future<({String? actor, String? shop})> _captureCloudContext() async {
    try {
      final cloud = CloudSyncService();
      final actor = await cloud.cachedCloudActorForIntent();
      final shop = await cloud.getLinkedShopId();
      if (actor == null ||
          actor.isEmpty ||
          shop == null ||
          shop.isEmpty ||
          actor != await cloud.cachedCloudActorForIntent() ||
          shop != await cloud.getLinkedShopId()) {
        return (actor: null, shop: null);
      }
      return (actor: actor, shop: shop);
    } catch (_) {
      return (actor: null, shop: null);
    }
  }

  /// Creates an order, inserts line items, adjusts stock, returns the full [OrderEntity].
  Future<OrderEntity> createOrder({
    required List<CartItem> items,
    required int userId,
    int? customerId,
    required double discountAmount,
    required double taxAmount,
    required double paidAmount,
    required String paymentMethod,
    required String currencyCode,
    required double exchangeRate,

    /// What was physically handed over and given back, per currency - see
    /// order_tenders' table comment in app_database.dart. Optional: a plain
    /// single-currency sale (the common case, and every due/card sale)
    /// passes none, and no rows are written. Must already net out to
    /// [paidAmount] in base currency - this only persists the breakdown,
    /// it does not recompute paidAmount from it.
    List<OrderTenderEntity> tenderRows = const [],

    /// The customer used a loyalty reward on this sale.
    bool loyaltyRedeemed = false,

    /// The restaurant table this sale was for (a table's bill).
    String? tableNumber,

    /// Opt-in atomic settlement of the persisted full table bill.
    List<CartItem>? expectedTableItems,
    List<CartItem>? tableRemainingItems,

    /// Dormant opt-in: explicit sealed recipe versions and stable retry identity.
    Map<int, String>? ingredientRecipeVersions,
    Map<int, OrderStockSelection>? stockSources,
    String? ingredientSaleRequestKey,
    IngredientLoyaltyContext? ingredientLoyaltyContext,
    OfferedPaymentSnapshot? offeredPayment,

    /// Dine-in service charge, added to the total, and its rate.
    double serviceCharge = 0,
    double serviceChargePercent = 0,
  }) async {
    final managedStock = stockSources != null;
    final sources =
        stockSources == null
            ? null
            : Map<int, OrderStockSelection>.unmodifiable(stockSources);
    if (managedStock && ingredientRecipeVersions != null) {
      throw ArgumentError(
        'Choose explicit stock sources or legacy recipe mode, not both',
      );
    }
    if (sources != null) {
      for (final selection in sources.values) {
        selection.validate();
      }
      if (items.any((i) => !sources.containsKey(i.product.id)) ||
          sources.keys.any((id) => !items.any((i) => i.product.id == id))) {
        throw ArgumentError('Stock sources must cover every product exactly');
      }
    }
    final ingredientMode =
        managedStock ||
        ingredientRecipeVersions != null ||
        ingredientSaleRequestKey != null;
    if (!ingredientMode &&
        (ingredientLoyaltyContext != null || offeredPayment != null)) {
      throw ArgumentError('Ingredient context requires ingredient mode');
    }
    if (ingredientMode && !_ingredientConsumptionEnabled) {
      throw StateError('INGREDIENT_CONSUMPTION_NOT_QUALIFIED');
    }
    if (ingredientMode &&
        ((!managedStock &&
                (ingredientRecipeVersions == null ||
                    ingredientRecipeVersions.isEmpty)) ||
            ingredientSaleRequestKey == null ||
            ingredientSaleRequestKey.trim().isEmpty ||
            ingredientSaleRequestKey.length > 200 ||
            ingredientSaleRequestKey.contains('\u0000'))) {
      throw ArgumentError(
        'Ingredient mode requires recipes and a stable request key',
      );
    }
    final recipes = Map<int, String>.unmodifiable(
      sources == null
          ? ingredientRecipeVersions ?? const {}
          : {
            for (final e in sources.entries)
              if (e.value.source == OrderStockSource.recipe)
                e.key: e.value.recipeVersionId!,
          },
    );
    if ((ingredientMode &&
            !managedStock &&
            items.any((item) => !recipes.containsKey(item.product.id))) ||
        recipes.keys.any((id) => !items.any((item) => item.product.id == id)) ||
        recipes.values.any((id) => id.trim().isEmpty)) {
      throw ArgumentError('Recipe selection does not match sale items');
    }
    if ((expectedTableItems == null) != (tableRemainingItems == null) ||
        (expectedTableItems != null && tableNumber == null)) {
      throw ArgumentError('Table settlement requires table and both snapshots');
    }
    // Freeze inputs before asynchronous work; callers cannot alter settlement.
    items = List<CartItem>.unmodifiable(items);
    tenderRows = List<OrderTenderEntity>.unmodifiable(tenderRows);
    expectedTableItems =
        expectedTableItems == null
            ? null
            : List<CartItem>.unmodifiable(expectedTableItems);
    tableRemainingItems =
        tableRemainingItems == null
            ? null
            : List<CartItem>.unmodifiable(tableRemainingItems);
    if (paymentMethod == 'due' && customerId == null) {
      throw ArgumentError('Guest customer cannot use due payment.');
    }

    // Only deduct stock if the linked shop has opted in to inventory
    // tracking (shops/{shopId}.stockTrackingEnabled, synced into
    // shop_profile.track_stock) - otherwise a shop that doesn't manage
    // inventory shouldn't have every sale silently move stock counts.
    final shopRows = await _db.db.query(
      'shop_profile',
      columns: ['track_stock', 'base_currency'],
      where: 'id = 1',
    );
    final trackStock =
        shopRows.isNotEmpty && (shopRows.first['track_stock'] as int?) == 1;
    // Cart line amounts and tender net amounts are in the shop's base currency.
    // A display/tender selection must never relabel that money on a receipt or
    // cloud order. Keep the old arguments source-compatible with existing callers.
    final baseCurrency = shopRows.first['base_currency'] as String? ?? 'USD';
    final currencies = await _db.db.query(
      'currencies',
      where: 'code = ?',
      whereArgs: [baseCurrency],
    );
    final rawPlaces = currencies.firstOrNull?['decimal_places'];
    final places =
        (rawPlaces is int ? rawPlaces : null) ??
        currencyPreset(baseCurrency)?.decimalPlaces ??
        2;
    final precision = MoneyPrecision(places);
    if (items.isEmpty ||
        items.any(
          (item) =>
              !item.qty.isFinite ||
              item.qty <= 0 ||
              !item.unitPrice.isFinite ||
              item.unitPrice < 0 ||
              !item.discount.isFinite ||
              item.discount < 0 ||
              item.lineTotal < 0,
        ) ||
        [
          discountAmount,
          taxAmount,
          paidAmount,
          serviceCharge,
        ].any((amount) => !amount.isFinite || amount < 0)) {
      throw ArgumentError('Invalid order amounts');
    }
    final subtotalUnits = items.fold<int>(
      0,
      (sum, item) => sum + precision.units(item.lineTotal),
    );
    final discountUnits = precision.units(discountAmount),
        taxUnits = precision.units(taxAmount),
        serviceUnits = precision.units(serviceCharge);
    final totalUnits = subtotalUnits - discountUnits + taxUnits + serviceUnits;
    if (totalUnits < 0) throw ArgumentError('Invalid order total');
    if (offeredPayment != null) {
      offeredPayment.validateContext(
        baseCode: baseCurrency,
        places: places,
        total: precision.value(totalUnits),
        paymentMethod: paymentMethod,
      );
      offeredPayment.validateSettlement(tenderRows, paidAmount);
    }
    final paidUnits = precision.units(paidAmount);
    final dueUnits = (totalUnits - paidUnits).clamp(0, 9007199254740991);
    final status = dueUnits > 0 ? 'due' : 'completed';
    if (ingredientMode && !managedStock && status != 'completed') {
      throw StateError('INGREDIENT_MODE_REQUIRES_COMPLETED_SALE');
    }
    final receiptNumber = _receiptNumber();
    final branch = await ThisBranch.load();
    if (await StockPerBranch.enabled() && branch == null) {
      throw StateError('BRANCH_RECONCILIATION_REQUIRED');
    }

    final ingredientConsumption = IngredientSaleConsumption();
    List<Object?> manifestItems(List<CartItem>? value) => [
      for (final item in value ?? const <CartItem>[])
        [
          item.product.id,
          item.product.name,
          item.product.costPrice,
          item.qty,
          item.unitPrice,
          item.discount,
          item.note,
          if (item.kitchenLineId != null) item.kitchenLineId,
        ],
    ];
    final recipeKeys = recipes.keys.toList()..sort();
    final ingredientManifest =
        ingredientMode
            ? jsonEncode({
              'version': 1,
              if (sources != null)
                'stockSources': [
                  for (final key in (sources.keys.toList()..sort()))
                    sources[key]!.manifest(key),
                ],
              'items': manifestItems(items),
              'user': userId,
              'customer': customerId,
              'discount': discountAmount,
              'tax': taxAmount,
              'paid': paidAmount,
              'paymentMethod': paymentMethod,
              'requestedCurrency': currencyCode,
              'baseCurrency': baseCurrency,
              'exchangeRate': exchangeRate,
              'tenders': [
                for (final row in tenderRows)
                  [row.kind, row.currencyCode, row.amount, row.amountInBase],
              ],
              'loyaltyRedeemed': loyaltyRedeemed,
              if (ingredientLoyaltyContext != null)
                'loyaltyContext': ingredientLoyaltyContext.toJson(),
              if (offeredPayment != null)
                'offeredPayment': offeredPayment.toJson(),
              'table': tableNumber,
              'tableExpected': manifestItems(expectedTableItems),
              'tableRemaining': manifestItems(tableRemainingItems),
              'serviceCharge': serviceCharge,
              'serviceChargePercent': serviceChargePercent,
              'recipes': [
                for (final key in recipeKeys) [key, recipes[key]],
              ],
            })
            : '';
    if (ingredientMode) {
      await RestaurantIngredientService(_db.db).ensureSchema();
      await ingredientConsumption.ensureSchema(_db.db);
      if (managedStock) {
        await OrderStockProvenance.ensureSchema(_db.db);
      }
      if (ingredientLoyaltyContext != null) {
        await IngredientLoyaltyEffect.ensureSchema(_db.db);
      }
      await IngredientSaleRequestStore.ensureSchema(_db.db);
    }

    final cloudContext = await _captureCloudContext();

    if (ingredientMode) await _beforeIngredientTransaction?.call();
    final order = await _db.db.transaction<OrderEntity>((txn) async {
      if (!ingredientMode &&
          await IngredientCheckoutMode(_db.db).hasUnresolved(executor: txn)) {
        throw StateError('UNRESOLVED_PAYMENT_REQUIRES_RECOVERY');
      }
      if (ingredientMode) {
        final attemptTables = await txn.rawQuery(
          "SELECT name FROM sqlite_master WHERE name='ingredient_checkout_attempts_v1'",
        );
        if (attemptTables.isNotEmpty) {
          final tombstones = await txn.query(
            'ingredient_checkout_attempts_v1',
            columns: ['abandoned_at'],
            where: 'request_key=?',
            whereArgs: [ingredientSaleRequestKey],
          );
          if (tombstones.isNotEmpty &&
              tombstones.single['abandoned_at'] != null) {
            throw StateError('CHECKOUT_ATTEMPT_ABANDONED');
          }
        }
        final journals = await txn.rawQuery(
          "SELECT name FROM sqlite_master WHERE name='ingredient_payment_journal_v1'",
        );
        if (journals.isNotEmpty) {
          final journal = await txn.query(
            'ingredient_payment_journal_v1',
            where: 'request_key=?',
            whereArgs: [ingredientSaleRequestKey],
          );
          if (journal.isNotEmpty &&
              (journal.single['terminal_kind'] == 'no_cash' ||
                  journal.single['terminal_kind'] == 'no_payment' ||
                  journal.single['final_payload'] == null ||
                  journal.single['sale_manifest'] != ingredientManifest)) {
            throw StateError('PAYMENT_JOURNAL_CONFLICT');
          }
          final active = await txn.query(
            'ingredient_payment_journal_v1',
            where: 'terminal_kind IS NULL',
          );
          if (active.isNotEmpty &&
              active.single['request_key'] != ingredientSaleRequestKey) {
            throw StateError('UNRESOLVED_PAYMENT_JOURNAL');
          }
        }
        final previous = await IngredientSaleRequestStore.replay(
          txn,
          ingredientSaleRequestKey!,
          ingredientManifest,
        );
        if (previous != null) return previous;
        if (_expectedIngredientCurrency != null) {
          final moneyProfile = await txn.query(
            'shop_profile',
            columns: ['base_currency'],
            where: 'id = 1',
          );
          final code = moneyProfile.single['base_currency'] as String? ?? 'USD';
          final currency = await txn.query(
            'currencies',
            columns: ['decimal_places'],
            where: 'code = ?',
            whereArgs: [code],
          );
          final currentPlaces =
              currency.firstOrNull?['decimal_places'] as int? ??
              currencyPreset(code)?.decimalPlaces ??
              2;
          if (code != _expectedIngredientCurrency ||
              currentPlaces != _expectedIngredientPlaces ||
              baseCurrency != code ||
              places != currentPlaces) {
            throw StateError('CHECKOUT_MONETARY_CONTEXT_CHANGED');
          }
        }
        // Legacy recipe-only mode retains its original global-stock guard.
        // Explicit managed sources account per line instead.
        final currentPolicy = await txn.query(
          'shop_profile',
          columns: ['track_stock'],
          where: 'id = 1',
        );
        if (!managedStock &&
            (trackStock ||
                currentPolicy.isEmpty ||
                currentPolicy.single['track_stock'] != 0)) {
          throw StateError('INGREDIENT_MODE_REQUIRES_FINISHED_STOCK_OFF');
        }
      }
      await OrderTenderValidation.validate(
        txn,
        baseCurrency: baseCurrency,
        decimalPlaces: places,
        paidAmount: paidAmount,
        rows: tenderRows,
        totalAmount: precision.value(totalUnits),
        paymentMethod: paymentMethod,
        offeredPayment: offeredPayment,
      );
      final managedBalances =
          managedStock
              ? await OrderStockProvenance.validateFinishedBalances(
                txn,
                items,
                sources!,
              )
              : <int, int>{};
      for (final item in items) {
        final missing = await txn.query(
          'app_settings',
          where: 'key=?',
          whereArgs: ['cloud_product_missing_${item.product.id}'],
        );
        if (missing.isNotEmpty) {
          throw StateError('PRODUCT_RECONCILIATION_REQUIRED');
        }
      }
      final id = await txn.insert('orders', {
        'cloud_actor_uid': cloudContext.actor,
        'cloud_shop_id': cloudContext.shop,
        'cloud_id': 'pos_${_uuid.v4()}',
        'branch_id': branch?.id,
        'branch_name': branch?.localizedName(arabic: false),
        'branch_address': branch?.address,
        'branch_phone': branch?.phone,
        'stock_applied': !managedStock && trackStock ? 1 : 0,
        'receipt_number': receiptNumber,
        'customer_id': customerId,
        'user_id': userId,
        'subtotal': precision.value(subtotalUnits),
        'discount_amount': precision.value(discountUnits),
        'tax_amount': precision.value(taxUnits),
        'total_amount': precision.value(totalUnits),
        'paid_amount': precision.value(paidUnits),
        'due_amount': precision.value(dueUnits),
        'currency_code': baseCurrency,
        'currency_decimal_places': places,
        'exchange_rate': 1.0,
        'payment_method': paymentMethod,
        'status': status,
        'loyalty_redeemed': loyaltyRedeemed ? 1 : 0,
        'table_number': tableNumber,
        'service_charge': precision.value(serviceUnits),
        'service_charge_percent': serviceChargePercent,
      });

      await ExactWireIntentStore.enrollNew(
        txn,
        kind: 'order-create',
        localId: id,
        actor: cloudContext.actor,
        shop: cloudContext.shop,
      );
      await InventoryLedger.begin(
        txn,
        kind: 'sale',
        reason: 'sale',
        reference: '$id',
        actorId: userId,
        branchId: branch?.id,
      );
      final ingredientLines = <IngredientSaleLine>[];
      for (final item in items) {
        final orderItemId = await txn.insert('order_items', {
          'order_id': id,
          'product_id': item.product.id,
          'product_name': item.product.name,
          'qty': item.qty,
          'unit_price': item.unitPrice,
          // Keep both historical calculation inputs unrounded so the saved
          // quantity/price/discount reproduce the canonical charged line.
          'discount': item.discount,
          'line_total': precision.round(item.lineTotal),
          'unit_cost': item.product.costPrice,
          'note': item.note,
        });
        if (ingredientMode && recipes.containsKey(item.product.id)) {
          ingredientLines.add(
            IngredientSaleLine(
              lineId: '$orderItemId',
              productId: item.product.id,
              recipeVersionId: recipes[item.product.id]!,
              soldQuantityMicro:
                  IngredientQuantity.parse(
                    item.qty.toString(),
                    IngredientUnit.count,
                  ).microUnits,
            ),
          );
        }
        if (managedStock
            ? sources![item.product.id]!.source == OrderStockSource.finished
            : trackStock) {
          final int updated;
          if (managedStock) {
            final remainder =
                managedBalances[item.product.id]! -
                IngredientQuantity.parse(
                  item.qty.toString(),
                  IngredientUnit.count,
                ).microUnits;
            managedBalances[item.product.id] = remainder;
            updated = await txn.rawUpdate(
              'UPDATE products SET stock_qty = ? WHERE id = ?',
              [remainder / 1000000, item.product.id],
            );
          } else {
            updated = await txn.rawUpdate(
              'UPDATE products SET stock_qty = stock_qty - ? WHERE id = ?',
              [item.qty, item.product.id],
            );
          }
          if (managedStock && updated != 1) {
            throw StateError('MANAGED_STOCK_PRODUCT_CHANGED');
          }
        }
      }

      for (final tender in tenderRows) {
        await txn.insert('order_tenders', {
          'order_id': id,
          'kind': tender.kind,
          'currency_code': tender.currencyCode,
          'amount': tender.amount,
          'amount_in_base': tender.amountInBase,
        });
      }

      if (ingredientMode) {
        if (ingredientLines.isNotEmpty) {
          await ingredientConsumption.apply(
            txn,
            orderId: id,
            lines: ingredientLines,
          );
        }
        if (managedStock) {
          await OrderStockProvenance.record(
            txn,
            orderId: id,
            sources: sources!,
          );
        }
        if (ingredientLoyaltyContext != null) {
          await IngredientLoyaltyEffect.apply(
            txn,
            orderId: id,
            context: ingredientLoyaltyContext,
          );
        }
        await IngredientSaleRequestStore.record(
          txn,
          ingredientSaleRequestKey!,
          ingredientManifest,
          id,
        );
      }
      if (expectedTableItems != null) {
        await TableSettlement.settle(
          txn,
          table: tableNumber!,
          expected: expectedTableItems,
          paid: items,
          remaining: tableRemainingItems!,
        );
        final kitchen = LocalKitchenFulfillmentStore(_db.db);
        final fulfillment = await kitchen.activeInTransaction(txn, tableNumber);
        if (fulfillment != null) {
          await kitchen.settleInTransaction(
            txn,
            operationId: 'sale:$id',
            billId: fulfillment.billId,
            actorId: userId,
            expectedCart: LocalKitchenCashier.lines(expectedTableItems!),
            remaining: LocalKitchenCashier.lines(tableRemainingItems!),
          );
        }
      }
      await InventoryLedger.end(txn);
      // Build the result before commit: decoding/read errors roll back too.
      final rows = await txn.query('orders', where: 'id = ?', whereArgs: [id]);
      return OrderEntity.fromMap(rows.single);
    });

    ProductService.invalidateGlobalCache();

    return order;
  }

  Future<List<OrderEntity>> listOrders({
    String? status,
    DateTime? from,
    DateTime? to,
    int? userId,
    bool includeArchived = true,
    bool financialEntries = false,
  }) async {
    final where = <String>[if (!includeArchived) 'is_archived = 0'];
    final args = <Object>[];

    if (status != null) {
      where.add('status = ?');
      args.add(status);
    }
    if (from != null) {
      where.add('julianday(created_at) >= julianday(?)');
      args.add(from.toIso8601String());
    }
    if (to != null) {
      where.add('julianday(created_at) <= julianday(?)');
      args.add(to.toIso8601String());
    }
    if (userId != null) {
      where.add('user_id = ?');
      args.add(userId);
    }

    final rows = await _db.db.query(
      financialEntries ? 'pos_financial_entries' : 'orders',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
    );
    return rows.map(OrderEntity.fromMap).toList();
  }

  Future<OrderEntity?> getById(int id) async {
    final rows = await _db.db.query('orders', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : OrderEntity.fromMap(rows.first);
  }

  Future<List<OrderItemEntity>> getItems(int orderId) async {
    if (orderId < 0) {
      final rows = await _db.db.rawQuery(
        'SELECT i.* FROM sale_return_items i JOIN sale_returns r ON r.id=i.return_id WHERE r.rowid=?',
        [-orderId],
      );
      return [
        for (final r in rows)
          OrderItemEntity(
            id: r['order_item_id'] as int,
            orderId: orderId,
            productId: r['product_id'] as int? ?? 0,
            productName: r['product_name'] as String,
            qty: -(r['qty'] as num).toDouble(),
            unitPrice:
                (r['line_total'] as num).toDouble() /
                (r['qty'] as num).toDouble(),
            discount: 0,
            lineTotal: -(r['line_total'] as num).toDouble(),
            unitCost: (r['unit_cost'] as num).toDouble(),
          ),
      ];
    }

    final orders = await _db.db.query(
      'orders',
      where: 'id=?',
      whereArgs: [orderId],
    );
    if (orders.firstOrNull?['source'] == 'web') {
      final states = await _db.db.query(
        'cloud_order_state',
        where: 'order_id=?',
        whereArgs: [orderId],
      );
      final receipt = states.firstOrNull?['receipt_json'] as String?;
      if (receipt != null) {
        final fields = decodeFirestoreFields(
          Map<String, dynamic>.from(jsonDecode(receipt) as Map),
        );
        final lines = fields['items'] as List? ?? [];
        return [
          for (var index = 0; index < lines.length; index++)
            OrderItemEntity(
              id: -(index + 1),
              orderId: orderId,
              productId: 0,
              productName:
                  (lines[index] as Map)['productName'] as String? ?? '',
              qty: ((lines[index] as Map)['quantity'] as num?)?.toDouble() ?? 0,
              unitPrice:
                  ((lines[index] as Map)['unitPrice'] as num?)?.toDouble() ?? 0,
              discount:
                  ((lines[index] as Map)['discount'] as num?)?.toDouble() ?? 0,
              lineTotal:
                  ((lines[index] as Map)['total'] as num?)?.toDouble() ?? 0,
              unitCost:
                  ((lines[index] as Map)['cost'] as num?)?.toDouble() ?? 0,
              note: (lines[index] as Map)['note'] as String?,
            ),
        ];
      }
    }
    final rows = await _db.db.query(
      'order_items',
      where: 'order_id = ?',
      whereArgs: [orderId],
      orderBy: 'id',
    );
    return rows.map(OrderItemEntity.fromMap).toList();
  }

  /// The tender/change breakdown for one order, if it was a mixed-currency
  /// sale (see order_tenders' table comment in app_database.dart) - empty
  /// for a plain single-currency sale.
  Future<List<OrderTenderEntity>> getTenders(int orderId) async {
    final rows = await _db.db.query(
      'order_tenders',
      where: 'order_id = ?',
      whereArgs: [orderId],
    );
    return rows.map(OrderTenderEntity.fromMap).toList();
  }

  /// Record a due payment and update the order. Returns the new
  /// `due_payments` row id, so callers can push the payment to the cloud
  /// (see CloudSyncService.pushDuePaymentToCloud) with a stable reference.
  Future<int> recordDuePayment({
    required int orderId,
    required double amount,
    required String method,
    required int userId,
    String? operationId,
  }) async {
    if (!amount.isFinite ||
        amount <= 0 ||
        (operationId != null &&
            !RegExp(r'^[A-Za-z0-9_.:-]{8,100}$').hasMatch(operationId))) {
      throw ArgumentError('Invalid payment');
    }
    final cloudContext = await _captureCloudContext();
    late final int paymentId;
    await _db.db.transaction((txn) async {
      final rows = await txn.query(
        'orders',
        where: 'id = ?',
        whereArgs: [orderId],
      );
      if (rows.isEmpty) throw StateError('Order no longer exists');
      final order = rows.first;
      // A retry identifies an existing effect, not a new settlement under
      // today's currency settings. Never round distinct requests into a match.
      bool sameRecordedAmount(Object? raw) {
        if (raw is! num) return false;
        final recorded = raw.toDouble();
        if (!recorded.isFinite || recorded <= 0) return false;
        if (recorded == amount) return true;
        // Recover harmless binary representation noise only when both values
        // provably describe the same supported minor-unit amount. This cannot
        // turn a historical anomalous .006 request into a recorded .01 effect.
        for (var places = 0; places <= 4; places++) {
          if (fitsSavedMoneyPrecision(recorded, places) &&
              fitsSavedMoneyPrecision(amount, places)) {
            final grid = MoneyPrecision(places);
            if (grid.units(recorded) == grid.units(amount)) return true;
          }
        }
        return false;
      }

      if (operationId != null) {
        final previous = await txn.query(
          'due_payments',
          where: 'operation_id = ?',
          whereArgs: [operationId],
        );
        if (previous.isNotEmpty) {
          final payment = previous.first;
          if (payment['order_id'] != orderId ||
              !sameRecordedAmount(payment['amount']) ||
              payment['method'] != method ||
              payment['user_id'] != userId) {
            throw StateError('Payment operation does not match');
          }
          paymentId = payment['id'] as int;
          return;
        }
      }

      Never incompatible() =>
          throw ArgumentError(
            'Saved monetary amounts require precision reconciliation',
          );
      int checkedPlaces(Object? raw) {
        if (raw is! int || raw < 0 || raw > 4) incompatible();
        return raw;
      }

      final rawCurrency = order['currency_code'];
      if (rawCurrency is! String || rawCurrency.trim().isEmpty) incompatible();
      final currency = rawCurrency;
      final savedPlaces = order['currency_decimal_places'];
      late final int places;
      if (savedPlaces != null) {
        // Explicit invalid historical metadata is never clamped or replaced.
        places = checkedPlaces(savedPlaces);
      } else {
        final currencies = await txn.query(
          'currencies',
          where: 'code = ?',
          whereArgs: [currency],
        );
        // Legitimate legacy orders retain a defined currency's grid only when
        // every saved value and the request fit it. Never invent a default of two places.
        places =
            currencies.isNotEmpty
                ? checkedPlaces(currencies.first['decimal_places'])
                : checkedPlaces(currencyPreset(currency)?.decimalPlaces);
      }
      final precision = MoneyPrecision(places);
      double source(String key) {
        final raw = order[key];
        if (raw is! num) incompatible();
        final value = raw.toDouble();
        if (!fitsSavedMoneyPrecision(value, places)) incompatible();
        return value;
      }

      final total = source('total_amount');
      final paid = source('paid_amount');
      final due = source('due_amount');
      if (!fitsSavedMoneyPrecision(amount, places)) incompatible();
      final amountUnits = precision.units(amount);
      if (amountUnits <= 0) throw ArgumentError('Invalid payment');
      final paidUnits = precision.units(paid);
      final totalUnits = precision.units(total);
      final dueUnits = precision.units(due);
      if (total < 0 ||
          paid < 0 ||
          due < 0 ||
          dueUnits != totalUnits - paidUnits) {
        throw StateError('Saved order balance requires reconciliation');
      }
      final currentShop =
          (await txn.query(
            'shop_profile',
            columns: ['base_currency'],
            where: 'id=1',
          )).firstOrNull;
      if (currentShop?['base_currency'] != null &&
          currentShop!['base_currency'] != currency) {
        throw StateError('CURRENCY_RECONCILIATION_REQUIRED');
      }

      final remaining = totalUnits - paidUnits;
      final conflicts = await txn.query(
        'cloud_order_state',
        columns: ['cloud_id'],
        where: 'order_id=? AND conflict IS NOT NULL',
        whereArgs: [orderId],
        limit: 1,
      );
      // Credit notes only apply to fully paid sales. If local history and
      // balance disagree, keep the existing payment and credit for review.
      final returns = await txn.query(
        'sale_returns',
        columns: ['id'],
        where: 'order_id=?',
        whereArgs: [orderId],
        limit: 1,
      );
      final returnRequests = await txn.query(
        'return_sync',
        columns: [
          'id',
          'status',
          'canonical_id',
          'receipt_json',
          'shop_id',
          'actor_uid',
        ],
        where: 'order_id=?',
        whereArgs: [orderId],
      );
      bool hasCancellationEvidence(Map<String, Object?> request) {
        bool nonempty(Object? value) => value is String && value.isNotEmpty;
        if (request['status'] != 'cancelled' ||
            request['canonical_id'] != null ||
            !nonempty(order['cloud_id']) ||
            !nonempty(request['id']) ||
            !nonempty(request['shop_id']) ||
            !nonempty(request['actor_uid'])) {
          return false;
        }
        try {
          final evidence = jsonDecode(request['receipt_json'] as String) as Map;
          return evidence['protocol'] == 'idempotent-order-returns-v1' &&
              evidence['status'] == 'cancelled' &&
              evidence['orderId'] == order['cloud_id'] &&
              evidence['operationId'] == request['id'] &&
              evidence['shopId'] == request['shop_id'] &&
              evidence['actorUid'] == request['actor_uid'];
        } catch (_) {
          return false;
        }
      }

      if (returns.isNotEmpty ||
          returnRequests.any((r) => !hasCancellationEvidence(r))) {
        throw StateError('RETURNED_SALE_IMMUTABLE');
      }
      final refreshHolds = await txn.query(
        'cloud_order_refresh_versions',
        columns: ['cloud_id'],
        where: 'cloud_id = ? AND must_refresh = 1',
        whereArgs: [order['cloud_id']],
        limit: 1,
      );
      if (conflicts.isNotEmpty ||
          refreshHolds.isNotEmpty ||
          ['cancelled', 'canceled'].contains(order['fulfillment_status']) ||
          [
            'refunded',
            'cancelled',
            'canceled',
            'voided',
            'void',
          ].contains(order['status']) ||
          remaining <= 0 ||
          amountUnits > remaining) {
        throw StateError(
          'Order balance changed or amount exceeds remaining due',
        );
      }
      paymentId = await txn.insert('due_payments', {
        'cloud_actor_uid': cloudContext.actor,
        'cloud_shop_id': cloudContext.shop,
        'order_id': orderId,
        'amount': precision.value(amountUnits),
        'method': method,
        'user_id': userId,
        'operation_id': operationId,
        'cloud_payment_id': 'pospay_${_uuid.v4()}',
      });
      await ExactWireIntentStore.enrollNew(
        txn,
        kind: 'order-payment',
        localId: paymentId,
        actor: cloudContext.actor,
        shop: cloudContext.shop,
      );
      await txn.update(
        'orders',
        {
          'paid_amount': precision.value(paidUnits + amountUnits),
          'due_amount': precision.value(remaining - amountUnits),
          'status': remaining == amountUnits ? 'completed' : 'due',
        },
        where: 'id = ?',
        whereArgs: [orderId],
      );
    });
    return paymentId;
  }

  /// List orders with outstanding dues.
  Future<List<OrderEntity>> listDueOrders() async {
    final rows = await _db.db.query(
      'orders',
      where:
          "due_amount > 0 AND status NOT IN ('refunded', 'cancelled', 'canceled', 'voided', 'void') AND COALESCE(fulfillment_status,'') NOT IN ('cancelled','canceled') AND id NOT IN (SELECT order_id FROM cloud_order_state WHERE conflict IS NOT NULL AND order_id IS NOT NULL)",
      orderBy: 'created_at ASC',
    );
    return rows.map(OrderEntity.fromMap).toList();
  }

  Future<List<DuePaymentEntity>> getDuePayments(int orderId) async {
    final rows = await _db.db.query(
      'due_payments',
      where: 'order_id = ?',
      whereArgs: [orderId],
      orderBy: 'paid_at DESC',
    );
    return rows.map(DuePaymentEntity.fromMap).toList();
  }
}
