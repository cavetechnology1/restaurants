import '../models/offered_payment_snapshot.dart';
import 'order_stock_provenance.dart';
import 'ingredient_loyalty_effect.dart';
import 'ingredient_payment_journal.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../auth/permissions.dart';
import '../database/app_database.dart';
import '../models/entities.dart';
import '../models/restaurant_ingredient.dart';
import 'ingredient_checkout_attempt.dart';
import 'order_service.dart';
import '../utils/currency_utils.dart';
import '../utils/money.dart';
import 'restaurant_ingredient_service.dart';

/// Exact, versioned input to a dormant ingredient checkout. Never rehydrates
/// price/cost or a recipe from the current catalog when resuming an attempt.
class IngredientCheckoutPayload {
  IngredientCheckoutPayload({
    required List<CartItem> items,
    required this.userId,
    this.customerId,
    required this.discountAmount,
    required this.taxAmount,
    required this.paidAmount,
    required this.paymentMethod,
    required this.currencyCode,
    required this.exchangeRate,
    required this.decimalPlaces,
    List<OrderTenderEntity> tenderRows = const [],
    this.loyaltyRedeemed = false,
    this.loyaltyContext,
    this.offeredPayment,
    this.tableNumber,
    List<CartItem>? expectedTableItems,
    List<CartItem>? tableRemainingItems,
    this.serviceCharge = 0,
    this.serviceChargePercent = 0,
    required Map<int, String> ingredientRecipeVersions,
    Map<int, OrderStockSelection>? stockSources,
  }) : items = List.unmodifiable(items),
       tenderRows = List.unmodifiable(tenderRows),
       expectedTableItems =
           expectedTableItems == null
               ? null
               : List.unmodifiable(expectedTableItems),
       tableRemainingItems =
           tableRemainingItems == null
               ? null
               : List.unmodifiable(tableRemainingItems),
       ingredientRecipeVersions = Map.unmodifiable(ingredientRecipeVersions),
       stockSources =
           stockSources == null ? null : Map.unmodifiable(stockSources);
  final List<CartItem> items;
  final int userId;
  final int decimalPlaces;
  final int? customerId;
  final double discountAmount,
      taxAmount,
      paidAmount,
      exchangeRate,
      serviceCharge,
      serviceChargePercent;
  final String paymentMethod, currencyCode;
  final List<OrderTenderEntity> tenderRows;
  final bool loyaltyRedeemed;
  final IngredientLoyaltyContext? loyaltyContext;
  final OfferedPaymentSnapshot? offeredPayment;
  final String? tableNumber;
  final List<CartItem>? expectedTableItems, tableRemainingItems;
  final Map<int, String> ingredientRecipeVersions;
  final Map<int, OrderStockSelection>? stockSources;
  Map<int, String> get effectiveRecipes =>
      stockSources == null
          ? ingredientRecipeVersions
          : {
            for (final e in stockSources!.entries)
              if (e.value.source == OrderStockSource.recipe)
                e.key: e.value.recipeVersionId!,
          };

  IngredientCheckoutPayload withRecipes(Map<int, String> versions) =>
      IngredientCheckoutPayload(
        items: items,
        userId: userId,
        customerId: customerId,
        discountAmount: discountAmount,
        taxAmount: taxAmount,
        paidAmount: paidAmount,
        paymentMethod: paymentMethod,
        currencyCode: currencyCode,
        exchangeRate: exchangeRate,
        decimalPlaces: decimalPlaces,
        tenderRows: tenderRows,
        loyaltyRedeemed: loyaltyRedeemed,
        loyaltyContext: loyaltyContext,
        offeredPayment: offeredPayment,
        tableNumber: tableNumber,
        expectedTableItems: expectedTableItems,
        tableRemainingItems: tableRemainingItems,
        serviceCharge: serviceCharge,
        serviceChargePercent: serviceChargePercent,
        ingredientRecipeVersions: versions,
        stockSources: stockSources,
      );

  static List<Map<String, Object?>>? _items(List<CartItem>? items) =>
      items
          ?.map(
            (i) => <String, Object?>{
              'product': i.product.toMap(),
              'qty': i.qty,
              'unitPrice': i.unitPrice,
              'discount': i.discount,
              'note': i.note,
              if (i.kitchenLineId != null) 'kitchenLineId': i.kitchenLineId,
            },
          )
          .toList();
  static List<CartItem>? _decodeItems(Object? value) =>
      (value as List?)?.map((v) {
        final i = Map<String, Object?>.from(v as Map);
        return CartItem(
          product: ProductEntity.fromMap(
            Map<String, Object?>.from(i['product'] as Map),
          ),
          qty: (i['qty'] as num).toDouble(),
          unitPrice: (i['unitPrice'] as num).toDouble(),
          discount: (i['discount'] as num).toDouble(),
          note: i['note'] as String?,
          kitchenLineId: i['kitchenLineId'] as String?,
        );
      }).toList();
  String encode() => IngredientCheckoutAttemptStore.canonicalPayload(
    jsonEncode({
      'version': 1,
      'decimalPlaces': decimalPlaces,
      'items': _items(items),
      'userId': userId,
      'customerId': customerId,
      'discountAmount': discountAmount,
      'taxAmount': taxAmount,
      'paidAmount': paidAmount,
      'paymentMethod': paymentMethod,
      'currencyCode': currencyCode,
      'exchangeRate': exchangeRate,
      'tenderRows': tenderRows.map((t) => t.toMap()).toList(),
      'loyaltyRedeemed': loyaltyRedeemed,
      if (loyaltyContext != null) 'loyaltyContext': loyaltyContext!.toJson(),
      if (offeredPayment != null) 'offeredPayment': offeredPayment!.toJson(),
      'tableNumber': tableNumber,
      'expectedTableItems': _items(expectedTableItems),
      'tableRemainingItems': _items(tableRemainingItems),
      'serviceCharge': serviceCharge,
      'serviceChargePercent': serviceChargePercent,
      if (stockSources != null)
        'stockSources': {
          for (final e in stockSources!.entries)
            '${e.key}': {
              'source': e.value.source.name,
              'recipeVersionId': e.value.recipeVersionId,
            },
        },
      'ingredientRecipeVersions': {
        for (final e in ingredientRecipeVersions.entries) '${e.key}': e.value,
      },
    }),
  );
  factory IngredientCheckoutPayload.decode(String value) {
    final m =
        jsonDecode(IngredientCheckoutAttemptStore.canonicalPayload(value))
            as Map<String, dynamic>;
    return IngredientCheckoutPayload(
      items: _decodeItems(m['items'])!,
      userId: m['userId'] as int,
      decimalPlaces: m['decimalPlaces'] as int,
      customerId: m['customerId'] as int?,
      discountAmount: (m['discountAmount'] as num).toDouble(),
      taxAmount: (m['taxAmount'] as num).toDouble(),
      paidAmount: (m['paidAmount'] as num).toDouble(),
      paymentMethod: m['paymentMethod'] as String,
      currencyCode: m['currencyCode'] as String,
      exchangeRate: (m['exchangeRate'] as num).toDouble(),
      tenderRows:
          (m['tenderRows'] as List)
              .map(
                (t) => OrderTenderEntity.fromMap(
                  Map<String, Object?>.from(t as Map),
                ),
              )
              .toList(),
      offeredPayment:
          m['offeredPayment'] == null
              ? null
              : OfferedPaymentSnapshot.fromJson(
                Map<String, dynamic>.from(m['offeredPayment'] as Map),
              ),
      loyaltyRedeemed: m['loyaltyRedeemed'] as bool,
      loyaltyContext:
          m['loyaltyContext'] == null
              ? null
              : IngredientLoyaltyContext.fromJson(
                Map<String, dynamic>.from(m['loyaltyContext'] as Map),
              ),
      tableNumber: m['tableNumber'] as String?,
      expectedTableItems: _decodeItems(m['expectedTableItems']),
      tableRemainingItems: _decodeItems(m['tableRemainingItems']),
      serviceCharge: (m['serviceCharge'] as num).toDouble(),
      serviceChargePercent: (m['serviceChargePercent'] as num).toDouble(),
      stockSources:
          m['stockSources'] == null
              ? null
              : {
                for (final e
                    in (m['stockSources'] as Map<String, dynamic>).entries)
                  int.parse(e.key): OrderStockSelection(
                    OrderStockSource.values.byName(e.value['source'] as String),
                    recipeVersionId: e.value['recipeVersionId'] as String?,
                  ),
              },
      ingredientRecipeVersions: {
        for (final e
            in (m['ingredientRecipeVersions'] as Map<String, dynamic>).entries)
          int.parse(e.key): e.value as String,
      },
    );
  }
  String saleManifest(String baseCurrency) {
    List<Object?> lines(List<CartItem>? xs) => [
      for (final i in xs ?? <CartItem>[])
        [
          i.product.id,
          i.product.name,
          i.product.costPrice,
          i.qty,
          i.unitPrice,
          i.discount,
          i.note,
          if (i.kitchenLineId != null) i.kitchenLineId,
        ],
    ];
    final recipes = effectiveRecipes;
    final keys = recipes.keys.toList()..sort();
    return jsonEncode({
      'version': 1,
      if (stockSources != null)
        'stockSources': [
          for (final key in (stockSources!.keys.toList()..sort()))
            stockSources![key]!.manifest(key),
        ],
      'items': lines(items),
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
        for (final t in tenderRows)
          [t.kind, t.currencyCode, t.amount, t.amountInBase],
      ],
      'loyaltyRedeemed': loyaltyRedeemed,
      if (loyaltyContext != null) 'loyaltyContext': loyaltyContext!.toJson(),
      if (offeredPayment != null) 'offeredPayment': offeredPayment!.toJson(),
      'table': tableNumber,
      'tableExpected': lines(expectedTableItems),
      'tableRemaining': lines(tableRemainingItems),
      'serviceCharge': serviceCharge,
      'serviceChargePercent': serviceChargePercent,
      'recipes': [
        for (final key in keys) [key, recipes[key]],
      ],
    });
  }

  Future<OrderEntity> commit(OrderService service, String key) =>
      service.createOrder(
        items: items,
        userId: userId,
        customerId: customerId,
        discountAmount: discountAmount,
        taxAmount: taxAmount,
        paidAmount: paidAmount,
        paymentMethod: paymentMethod,
        currencyCode: currencyCode,
        exchangeRate: exchangeRate,
        tenderRows: tenderRows,
        loyaltyRedeemed: loyaltyRedeemed,
        tableNumber: tableNumber,
        expectedTableItems: expectedTableItems,
        tableRemainingItems: tableRemainingItems,
        serviceCharge: serviceCharge,
        serviceChargePercent: serviceChargePercent,
        ingredientRecipeVersions:
            stockSources == null ? ingredientRecipeVersions : null,
        stockSources: stockSources,
        ingredientSaleRequestKey: key,
        ingredientLoyaltyContext: loyaltyContext,
        offeredPayment: offeredPayment,
      );
}

/// Not wired to normal cashier UI. One local register slot, regardless of actor
/// or table, prevents a session switch from silently creating another attempt.
class IngredientCheckoutCoordinator {
  IngredientCheckoutCoordinator({required this.currentUser})
    : _enabled = false,
      _recoveryOnly = false,
      _afterSaleCommit = null;
  @visibleForTesting
  IngredientCheckoutCoordinator.forQualification({
    required this.currentUser,
    Future<void> Function()? afterSaleCommit,
  }) : _enabled = true,
       _recoveryOnly = false,
       _afterSaleCommit = afterSaleCommit;
  IngredientCheckoutCoordinator.forRecovery({required this.currentUser})
    : _enabled = true,
      _recoveryOnly = true,
      _afterSaleCommit = null;
  final bool _recoveryOnly;
  final UserSession? Function() currentUser;
  final bool _enabled;
  final Future<void> Function()? _afterSaleCommit;
  static const _scope = 'local-register';
  IngredientCheckoutAttemptStore get _store =>
      IngredientCheckoutAttemptStore(AppDatabase.instance.db);
  void _authorize(int userId) {
    if (!_enabled) throw StateError('INGREDIENT_CHECKOUT_NOT_QUALIFIED');
    final user = currentUser();
    if (user == null ||
        user.id != userId ||
        !roleCan(user.role, Permission.sell)) {
      throw StateError('CHECKOUT_ACTOR_CHANGED');
    }
  }

  Future<void> _validateBeforePrepare(
    IngredientCheckoutPayload p, {
    bool preTender = false,
  }) async {
    if (p.loyaltyContext != null &&
        p.loyaltyContext!.customerId != p.customerId) {
      throw ArgumentError('Frozen loyalty customer mismatch');
    }
    if (p.userId <= 0 ||
        p.items.isEmpty ||
        p.currencyCode.isEmpty ||
        p.exchangeRate != 1 ||
        p.decimalPlaces < 0 ||
        p.decimalPlaces > 4 ||
        (p.expectedTableItems == null) != (p.tableRemainingItems == null) ||
        (p.expectedTableItems != null && p.tableNumber == null) ||
        p.items.any(
          (i) =>
              i.product.id <= 0 ||
              !i.qty.isFinite ||
              i.qty <= 0 ||
              !i.unitPrice.isFinite ||
              i.unitPrice < 0 ||
              !i.discount.isFinite ||
              i.discount < 0 ||
              i.lineTotal < 0,
        ) ||
        [
          p.discountAmount,
          p.taxAmount,
          p.paidAmount,
          p.serviceCharge,
          p.serviceChargePercent,
        ].any((v) => !v.isFinite || v < 0) ||
        p.items.any(
          (i) =>
              !(p.stockSources ?? p.ingredientRecipeVersions).containsKey(
                i.product.id,
              ),
        ) ||
        (p.stockSources ?? p.ingredientRecipeVersions).keys.any(
          (id) => !p.items.any((i) => i.product.id == id),
        )) {
      throw ArgumentError('Invalid complete ingredient checkout payload');
    }
    if (p.stockSources != null) {
      for (final selection in p.stockSources!.values) {
        selection.validate();
      }
      if (p.ingredientRecipeVersions.isNotEmpty) {
        throw ArgumentError('Mixed payload uses only stockSources');
      }
    }
    if (p.paymentMethod == 'due' &&
        (p.paidAmount != 0 || p.tenderRows.isNotEmpty)) {
      throw ArgumentError('Due is unpaid credit, not collected money');
    }
    if (['card', 'whish'].contains(p.paymentMethod) &&
        p.tenderRows.any((t) => t.kind != 'tender')) {
      throw ArgumentError('Observed external payment has no change');
    }
    if (p.paymentMethod == 'due' && p.customerId == null) {
      throw ArgumentError('Guest cannot use due payment');
    }
    for (final item in p.items) {
      IngredientQuantity.parse(item.qty.toString(), IngredientUnit.count);
    }
    p.encode(); // Also rejects non-finite nested snapshots before a durable slot exists.
    final precision = MoneyPrecision(p.decimalPlaces);
    // Observations must already be valid minor-unit amounts, not values that
    // become valid only after rounding. Keep ordinary checkout unchanged.
    if (p.offeredPayment == null && p.paymentMethod == 'whish') {
      bool exact(double amount) =>
          amount.isFinite &&
          amount >= 0 &&
          precision.value(precision.units(amount)) == amount;
      if (!exact(p.paidAmount) ||
          p.tenderRows.any(
            (t) =>
                !exact(t.amount) ||
                !exact(t.amountInBase) ||
                t.currencyCode != p.currencyCode ||
                t.amount != t.amountInBase,
          )) {
        throw ArgumentError('Whish requires exact base-currency observations');
      }
    }
    final total =
        p.items.fold<int>(0, (sum, i) => sum + precision.units(i.lineTotal)) -
        precision.units(p.discountAmount) +
        precision.units(p.taxAmount) +
        precision.units(p.serviceCharge);
    if (!preTender &&
        p.offeredPayment == null &&
        p.paymentMethod == 'whish' &&
        precision.units(p.paidAmount) != total) {
      throw ArgumentError('Whish requires the exact full observed amount');
    }
    if (p.offeredPayment != null) {
      p.offeredPayment!.validateContext(
        baseCode: p.currencyCode,
        places: p.decimalPlaces,
        total: precision.value(total),
        paymentMethod: p.paymentMethod,
      );
      if (!preTender) {
        p.offeredPayment!.validateSettlement(p.tenderRows, p.paidAmount);
      }
    }
    if (total < 0 ||
        (!preTender &&
            (p.stockSources == null ||
                !['due', 'card'].contains(p.paymentMethod)) &&
            precision.units(p.paidAmount) < total)) {
      throw ArgumentError('Completed sale required');
    }
    if (p.tenderRows.any(
      (t) =>
          !['tender', 'change'].contains(t.kind) ||
          t.currencyCode.isEmpty ||
          !t.amount.isFinite ||
          t.amount < 0 ||
          !t.amountInBase.isFinite ||
          t.amountInBase < 0,
    )) {
      throw ArgumentError('Invalid tenders');
    }
    if (!preTender &&
        p.offeredPayment == null &&
        p.tenderRows.isNotEmpty &&
        p.tenderRows.fold<int>(
              0,
              (sum, t) =>
                  sum +
                  (t.kind == 'change' ? -1 : 1) *
                      precision.units(t.amountInBase),
            ) !=
            precision.units(p.paidAmount)) {
      throw ArgumentError('Tender total mismatch');
    }
    final db = AppDatabase.instance.db;
    final profile = (await db.query('shop_profile', where: 'id=1')).single;
    final code = profile['base_currency'] as String? ?? 'USD';
    final currency = await db.query(
      'currencies',
      where: 'code=?',
      whereArgs: [code],
    );
    final places =
        currency.firstOrNull?['decimal_places'] as int? ??
        currencyPreset(code)?.decimalPlaces ??
        2;
    if ((p.stockSources == null && profile['track_stock'] != 0) ||
        code != p.currencyCode ||
        places != p.decimalPlaces) {
      throw StateError('CHECKOUT_CONTEXT_CHANGED');
    }
    if (preTender && p.stockSources != null) {
      await OrderStockProvenance.validateFinishedBalances(
        db,
        p.items,
        p.stockSources!,
      );
    }
    await RestaurantIngredientService(db).ensureSchema();
    for (final e in p.effectiveRecipes.entries) {
      final versions = await db.query(
        'restaurant_recipe_versions_v1',
        where: 'id=? AND product_id=? AND sealed=1',
        whereArgs: [e.value, e.key],
      );
      if (versions.length != 1) {
        throw ArgumentError('Explicit sealed recipe required');
      }
      final lines = await db.query(
        'restaurant_recipe_lines_v1',
        where: 'recipe_id=?',
        whereArgs: [e.value],
      );
      if (lines.isEmpty) {
        throw ArgumentError('Recipe lines required');
      }
      for (final item in p.items.where((i) => i.product.id == e.key)) {
        final sold =
            IngredientQuantity.parse(
              item.qty.toString(),
              IngredientUnit.count,
            ).microUnits;
        for (final line in lines) {
          final product =
              BigInt.from(line['quantity_micro'] as int) * BigInt.from(sold);
          final scale = BigInt.from(IngredientQuantity.scale);
          if (product.remainder(scale) != BigInt.zero) {
            throw ArgumentError('Recipe consumption exceeds exact precision');
          }
          IngredientQuantity.bounded(product ~/ scale);
        }
      }
    }
  }

  IngredientPaymentJournal get _journal =>
      IngredientPaymentJournal(AppDatabase.instance.db);
  Future<IngredientPaymentJournalEntry> beginTender(
    IngredientCheckoutPayload basis,
  ) async {
    if (_recoveryOnly) throw StateError('RECOVERY_ONLY_NO_NEW_CHECKOUT');
    _authorize(basis.userId);
    if (basis.paidAmount != 0 || basis.tenderRows.isNotEmpty) {
      throw ArgumentError('Pre-tender basis cannot include received tender');
    }
    // Validate economics without inventing any collected amount.
    await _validateBeforePrepare(basis, preTender: true);
    if (basis.loyaltyContext != null) {
      await IngredientLoyaltyEffect.validateBeforeTender(
        AppDatabase.instance.db,
        basis.loyaltyContext!,
        redeemed: basis.loyaltyRedeemed,
      );
    }
    _authorize(basis.userId);
    final result = await _journal.begin(
      basis: IngredientPaymentJournal.basisOf(basis.encode()),
      actorId: basis.userId,
    );
    _authorize(basis.userId);
    return result;
  }

  Future<IngredientPaymentJournalEntry?> unresolvedPayment() async {
    if (!_enabled) throw StateError('INGREDIENT_CHECKOUT_NOT_QUALIFIED');
    final result = await _journal.active();
    if (result != null) _authorize(result.actorId);
    return result;
  }

  Future<IngredientCheckoutAttempt> recordTender({
    required String expectedRequestKey,
    required IngredientCheckoutPayload payload,
  }) async {
    _authorize(payload.userId);
    if (payload.paymentMethod != 'due' && payload.tenderRows.isEmpty) {
      throw ArgumentError('Explicit recorded tender required');
    }
    await _validateBeforePrepare(payload);
    _authorize(payload.userId);
    final result = await _journal.recordTender(
      expectedKey: expectedRequestKey,
      expectedBasis: IngredientPaymentJournal.basisOf(payload.encode()),
      finalPayload: payload.encode(),
      saleManifest: payload.saleManifest(payload.currencyCode),
      actorId: payload.userId,
    );
    _authorize(payload.userId);
    return result;
  }

  Future<void> declareNoCash({
    required String expectedRequestKey,
    required String reason,
  }) async {
    final entry = await unresolvedPayment();
    if (entry == null || entry.requestKey != expectedRequestKey) {
      throw StateError('PAYMENT_CHANGED');
    }
    _authorize(entry.actorId);
    await _journal.declareNoCash(
      expectedKey: expectedRequestKey,
      actorId: entry.actorId,
      reason: reason,
    );
  }

  Future<OrderEntity?> reconcilePaymentReceipt({
    required String expectedRequestKey,
  }) async {
    final entry = await unresolvedPayment();
    if (entry == null || entry.requestKey != expectedRequestKey) {
      throw StateError('PAYMENT_CHANGED');
    }
    _authorize(entry.actorId);
    final db = AppDatabase.instance.db;
    final exists = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE name='restaurant_sale_requests_v1'",
    );
    if (exists.isEmpty) return null;
    final mappings = await db.query(
      'restaurant_sale_requests_v1',
      where: 'request_key=?',
      whereArgs: [expectedRequestKey],
    );
    if (mappings.isEmpty) return null;
    if (mappings.length != 1 ||
        entry.finalPayload == null ||
        mappings.single['manifest'] != entry.saleManifest) {
      throw StateError('PAYMENT_RECEIPT_CONFLICT');
    }
    final receipts = await db.query(
      'orders',
      where: 'id=?',
      whereArgs: [mappings.single['order_id']],
    );
    if (receipts.length != 1) throw StateError('PAYMENT_RECEIPT_CONFLICT');
    final payload = IngredientCheckoutPayload.decode(entry.finalPayload!);
    if (payload.saleManifest(payload.currencyCode) != entry.saleManifest) {
      throw StateError('PAYMENT_RECEIPT_CONFLICT');
    }
    final receipt = OrderEntity.fromMap(receipts.single);
    if (receipt.userId != entry.actorId) {
      throw StateError('PAYMENT_RECEIPT_CONFLICT');
    }
    _authorize(entry.actorId);
    await _store.markCommitted(
      requestKey: expectedRequestKey,
      orderId: receipt.id,
      expectedManifest: entry.saleManifest!,
    );
    _authorize(entry.actorId);
    return receipt;
  }

  Future<void> acknowledgePaymentReceipt({
    required String expectedRequestKey,
    required int orderId,
    required String reason,
  }) async {
    final entry = await unresolvedPayment();
    if (entry == null ||
        entry.requestKey != expectedRequestKey ||
        entry.saleManifest == null) {
      throw StateError('PAYMENT_CHANGED');
    }
    _authorize(entry.actorId);
    await _journal.reviewReceipt(
      expectedKey: expectedRequestKey,
      actorId: entry.actorId,
      orderId: orderId,
      expectedManifest: entry.saleManifest!,
      reason: reason,
    );
  }

  Future<IngredientCheckoutAttempt> prepare(
    IngredientCheckoutPayload payload,
  ) async {
    if (_recoveryOnly) throw StateError('RECOVERY_ONLY_NO_NEW_CHECKOUT');
    _authorize(payload.userId);
    await _validateBeforePrepare(payload);
    _authorize(payload.userId);
    final result = await _store.prepare(
      scope: _scope,
      payload: payload.encode(),
    );
    _authorize(payload.userId);
    return result;
  }

  Future<IngredientCheckoutAttempt?> pending() async {
    if (!_enabled) throw StateError('INGREDIENT_CHECKOUT_NOT_QUALIFIED');
    final attempt = await _store.pending(_scope);
    if (attempt != null) {
      _authorize(IngredientCheckoutPayload.decode(attempt.payload).userId);
    }
    return attempt;
  }

  Future<void> abandon({
    required String expectedRequestKey,
    required String reason,
  }) async {
    final attempt = await pending();
    if (attempt == null || attempt.requestKey != expectedRequestKey) {
      throw StateError('CHECKOUT_ATTEMPT_CHANGED');
    }
    final payload = IngredientCheckoutPayload.decode(attempt.payload);
    _authorize(payload.userId);
    await _store.abandon(
      expectedRequestKey: expectedRequestKey,
      expectedPayload: attempt.payload,
      actorId: payload.userId,
      reason: reason,
    );
  }

  Future<OrderEntity> resume({String? expectedRequestKey}) async {
    final attempt = await pending();
    if (attempt == null) throw StateError('NO_PENDING_CHECKOUT');
    if (expectedRequestKey != null &&
        attempt.requestKey != expectedRequestKey) {
      throw StateError('CHECKOUT_ATTEMPT_CHANGED');
    }
    final payload = IngredientCheckoutPayload.decode(attempt.payload);
    _authorize(payload.userId);
    final db = AppDatabase.instance.db;
    final requestTable = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE name='restaurant_sale_requests_v1'",
    );
    if (requestTable.isNotEmpty) {
      final linked = await db.rawQuery(
        'SELECT o.*, r.manifest AS checkout_manifest FROM restaurant_sale_requests_v1 r JOIN orders o ON o.id=r.order_id WHERE r.request_key=?',
        [attempt.requestKey],
      );
      if (linked.isNotEmpty) {
        final expected = payload.saleManifest(payload.currencyCode);
        if (linked.single['checkout_manifest'] != expected) {
          throw StateError('CHECKOUT_RECEIPT_CONFLICT');
        }
        final receipt = OrderEntity.fromMap(linked.single);
        _authorize(payload.userId);
        await _store.markCommitted(
          requestKey: attempt.requestKey,
          orderId: receipt.id,
          expectedManifest: expected,
        );
        return receipt;
      }
    }
    final receipt = await payload.commit(
      // This entire coordinator is dormant outside its qualification constructor.
      // ignore: invalid_use_of_visible_for_testing_member
      OrderService.forIngredientQualification(
        expectedBaseCurrency: payload.currencyCode,
        expectedDecimalPlaces: payload.decimalPlaces,
        beforeIngredientTransaction: () async => _authorize(payload.userId),
      ),
      attempt.requestKey,
    );
    // A crash here intentionally leaves the immutable attempt pending. Resume
    // repeats the SAME request and receives the original order, then acknowledges.
    await _afterSaleCommit?.call();
    _authorize(payload.userId);
    await _store.markCommitted(
      requestKey: attempt.requestKey,
      orderId: receipt.id,
      expectedManifest: payload.saleManifest(receipt.currencyCode),
    );
    return receipt;
  }
}
