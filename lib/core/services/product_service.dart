import 'inventory_ledger.dart';
import 'dart:async';
import 'dart:convert';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/scale_barcode_parser.dart';
import 'package:cave_restaurants/core/utils/product_csv.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/stock_count_intents.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show ConflictAlgorithm;

/// A successful local save remains available when cloud synchronization is full.
class ProductCreateResult {
  const ProductCreateResult._(this.id, this.limitReached, this.cloudPending);
  const ProductCreateResult.ok(int id, {bool cloudPending = false})
    : this._(id, false, cloudPending);
  const ProductCreateResult.limitReached() : this._(null, true, false);
  final int? id;
  final bool limitReached;
  final bool cloudPending;
}

/// Result of [ProductService.findByScannedCode]: a matched product, plus
/// (for a weight-based product matched via a decoded scale barcode) the
/// weight that was scanned.
class ScannedProductMatch {
  const ScannedProductMatch({required this.product, this.decodedWeightKg});

  final ProductEntity product;

  /// Weight decoded from a scale barcode, normalized to kg regardless of
  /// whether the shop's [ScaleBarcodeConfig.valueType] is 'weightGrams' or
  /// 'price' (for 'price', this is `decodedPrice / product.sellPrice`).
  /// Null for an ordinary exact-barcode match, since no scale decoding was
  /// involved.
  final double? decodedWeightKg;
}

/// Outcome of [ProductService.importCsvRows].
class ProductCsvImportSummary {
  const ProductCsvImportSummary({
    required this.created,
    required this.updated,
    required this.skipped,
    required this.errors,
    required this.limitReached,
  });

  final int created;
  final int updated;
  final int skipped;
  final List<String> errors;

  /// The shop's plan/license product limit stopped the import partway -
  /// rows after the one that hit it were not attempted.
  final bool limitReached;
}

class ProductService {
  ProductService(this._cloudSync, [LicenseService? licenseService])
    : _licenseService = licenseService ?? LicenseService();

  final CloudSyncService _cloudSync;
  final LicenseService _licenseService;
  final _db = AppDatabase.instance;

  static List<ProductEntity>? _activeProductsCache;
  static Map<String, ProductEntity>? _barcodeIndex;
  static Future<void>? _cacheWarmupFuture;
  static int _cacheGeneration = 0;

  String _normalizeBarcode(String barcode) => barcode.trim();

  Future<void> warmUpCache() {
    _cacheWarmupFuture ??= _rebuildActiveProductCache();
    return _cacheWarmupFuture!;
  }

  Future<void> _rebuildActiveProductCache() async {
    final generation = _cacheGeneration;
    final rows = await _db.db.query(
      'products',
      where:
          "is_active = 1 AND NOT EXISTS (SELECT 1 FROM app_settings WHERE key = 'cloud_product_missing_' || products.id)",
      orderBy: 'name',
    );
    final products = rows.map(ProductEntity.fromMap).toList(growable: false);
    final barcodeMap = <String, ProductEntity>{};
    for (final product in products) {
      final normalized = _normalizeBarcode(product.barcode);
      if (normalized.isNotEmpty) {
        barcodeMap[normalized] = product;
      }
    }
    if (generation != _cacheGeneration) return;
    _activeProductsCache = products;
    _barcodeIndex = barcodeMap;
  }

  void _invalidateCache() => invalidateGlobalCache();

  static void invalidateGlobalCache() {
    _cacheGeneration++;
    _activeProductsCache = null;
    _barcodeIndex = null;
    _cacheWarmupFuture = null;
  }

  // ── Categories ──────────────────────────────

  Future<List<CategoryEntity>> listCategories() async {
    final rows = await _db.db.query(
      'categories',
      orderBy: 'display_order ASC, name ASC',
    );
    return rows.map(CategoryEntity.fromMap).toList();
  }

  Future<int> createCategory(
    String name, {
    String? imageUrl,
    int displayOrder = 0,
    bool isActive = true,
    int? parentId,
  }) async {
    final data = <String, dynamic>{
      'name': name,
      'display_order': displayOrder,
      'is_active': isActive ? 1 : 0,
      'parent_id': parentId,
      'sync_status': 'pending',
    };
    if (imageUrl != null && imageUrl.isNotEmpty) data['image_url'] = imageUrl;
    return await _db.db.insert('categories', data);
  }

  Future<void> updateCategory(
    int id,
    String name, {
    String? imageUrl,
    int displayOrder = 0,
    bool isActive = true,
    int? parentId,
  }) async {
    final data = <String, dynamic>{
      'name': name,
      'display_order': displayOrder,
      'is_active': isActive ? 1 : 0,
      'parent_id': parentId,
      'sync_status': 'pending',
    };
    data['image_url'] = (imageUrl?.isNotEmpty == true) ? imageUrl : null;
    await _db.db.update('categories', data, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteCategory(int id) async {
    // Unlink products from this category first
    await _db.db.rawUpdate(
      'UPDATE products SET category_id = NULL WHERE category_id = ?',
      [id],
    );
    await _db.db.delete('categories', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> productCountForCategory(int categoryId) async {
    final result = await _db.db.rawQuery(
      'SELECT COUNT(*) as cnt FROM products WHERE category_id = ? AND is_active = 1',
      [categoryId],
    );
    return (result.first['cnt'] as int?) ?? 0;
  }

  // ── Brands ────────────────────────────────

  Future<List<BrandEntity>> listBrands() async {
    final rows = await _db.db.query(
      'brands',
      orderBy: 'display_order ASC, name ASC',
    );
    return rows.map(BrandEntity.fromMap).toList();
  }

  Future<int> createBrand(
    String name, {
    String? imageUrl,
    int displayOrder = 0,
    bool isActive = true,
  }) async {
    final data = <String, dynamic>{
      'name': name,
      'display_order': displayOrder,
      'is_active': isActive ? 1 : 0,
      'sync_status': 'pending',
    };
    if (imageUrl != null && imageUrl.isNotEmpty) data['image_url'] = imageUrl;
    return await _db.db.insert('brands', data);
  }

  Future<void> updateBrand(
    int id,
    String name, {
    String? imageUrl,
    int displayOrder = 0,
    bool isActive = true,
  }) async {
    final data = <String, dynamic>{
      'name': name,
      'display_order': displayOrder,
      'is_active': isActive ? 1 : 0,
      'sync_status': 'pending',
    };
    data['image_url'] = (imageUrl?.isNotEmpty == true) ? imageUrl : null;
    await _db.db.update('brands', data, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteBrand(int id) async {
    await _db.db.rawUpdate(
      'UPDATE products SET brand_id = NULL WHERE brand_id = ?',
      [id],
    );
    await _db.db.delete('brands', where: 'id = ?', whereArgs: [id]);
  }

  Future<int> productCountForBrand(int brandId) async {
    final result = await _db.db.rawQuery(
      'SELECT COUNT(*) as cnt FROM products WHERE brand_id = ? AND is_active = 1',
      [brandId],
    );
    return (result.first['cnt'] as int?) ?? 0;
  }

  // ── Products ────────────────────────────────

  Future<List<ProductEntity>> listProducts({bool activeOnly = true}) async {
    if (activeOnly && _activeProductsCache != null) {
      return List<ProductEntity>.unmodifiable(_activeProductsCache!);
    }

    final generation = _cacheGeneration;
    final where =
        activeOnly
            ? "is_active = 1 AND NOT EXISTS (SELECT 1 FROM app_settings WHERE key = 'cloud_product_missing_' || products.id)"
            : null;
    final rows = await _db.db.query('products', where: where, orderBy: 'name');
    final products = rows.map(ProductEntity.fromMap).toList();
    if (activeOnly && generation == _cacheGeneration) {
      _activeProductsCache = products;
      final barcodeMap = <String, ProductEntity>{};
      for (final product in products) {
        final normalized = _normalizeBarcode(product.barcode);
        if (normalized.isNotEmpty) {
          barcodeMap[normalized] = product;
        }
      }
      _barcodeIndex = barcodeMap;
    }
    return List<ProductEntity>.unmodifiable(products);
  }

  Future<ProductEntity?> findByBarcode(String barcode) async {
    final normalized = _normalizeBarcode(barcode);
    if (normalized.isEmpty) return null;

    if (_barcodeIndex == null) {
      await warmUpCache();
    }

    final cached = _barcodeIndex?[normalized];
    if (cached != null) return cached;

    final rows = await _db.db.query(
      'products',
      where:
          "barcode = ? AND is_active = 1 AND NOT EXISTS (SELECT 1 FROM app_settings WHERE key = 'cloud_product_missing_' || products.id)",
      whereArgs: [normalized],
    );
    return rows.isEmpty ? null : ProductEntity.fromMap(rows.first);
  }

  /// Tries an exact barcode match first (same as [findByBarcode]); if that
  /// fails and this shop has a scale-barcode config enabled, tries decoding
  /// [raw] as a scale-printed barcode (PLU + weight/price) and matching a
  /// weight-based product by its PLU. Returns null if neither matches.
  Future<ScannedProductMatch?> findByScannedCode(String raw) async {
    final exact = await findByBarcode(raw);
    if (exact != null) return ScannedProductMatch(product: exact);

    final config = await _scaleBarcodeConfig();
    if (config == null || !config.enabled) return null;

    final decoded = ScaleBarcodeParser.parse(_normalizeBarcode(raw), config);
    if (decoded == null) return null;

    final rows = await _db.db.query(
      'products',
      where:
          "barcode = ? AND pricing_method = 'weight' AND is_active = 1 AND NOT EXISTS (SELECT 1 FROM app_settings WHERE key = 'cloud_product_missing_' || products.id)",
      whereArgs: [decoded.plu],
    );
    if (rows.isEmpty) return null;
    final product = ProductEntity.fromMap(rows.first);

    var weightKg = decoded.weightKg;
    if (weightKg == null &&
        decoded.decodedPrice != null &&
        product.sellPrice > 0) {
      weightKg = decoded.decodedPrice! / product.sellPrice;
    }
    return ScannedProductMatch(product: product, decodedWeightKg: weightKg);
  }

  Future<ScaleBarcodeConfig?> _scaleBarcodeConfig() async {
    final rows = await _db.db.query(
      'shop_profile',
      columns: ['scale_barcode_config'],
      where: 'id = 1',
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['scale_barcode_config'] as String?;
    if (raw == null || raw.isEmpty) return null;
    try {
      return ScaleBarcodeConfig.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ProductEntity?> findBySku(String sku) async {
    final rows = await _db.db.query(
      'products',
      where:
          "sku = ? AND is_active = 1 AND NOT EXISTS (SELECT 1 FROM app_settings WHERE key = 'cloud_product_missing_' || products.id)",
      whereArgs: [sku],
    );
    return rows.isEmpty ? null : ProductEntity.fromMap(rows.first);
  }

  Future<List<ProductEntity>> search(String query) async {
    final rows = await _db.db.query(
      'products',
      where:
          "(name LIKE ? OR sku LIKE ? OR barcode LIKE ?) AND is_active = 1 AND NOT EXISTS (SELECT 1 FROM app_settings WHERE key = 'cloud_product_missing_' || products.id)",
      whereArgs: ['%$query%', '%$query%', '%$query%'],
    );
    return rows.map(ProductEntity.fromMap).toList();
  }

  /// Local allowances and cloud allowances are independent. Remote quota or
  /// network failures leave the local product pending without deleting it.
  Future<void> assertCatalogPricing(ProductEntity product) async {
    final rows = await _db.db.query(
      'shop_profile',
      columns: ['base_currency'],
      limit: 1,
    );
    final base = rows.firstOrNull?['base_currency'] as String? ?? 'USD';
    final pending =
        product.cloudId == null
            ? <Map<String, Object?>>[]
            : await _db.db.query(
              'app_settings',
              where: 'key = ?',
              whereArgs: ['catalog_currency_review_${product.cloudId}'],
            );
    if (product.currencyCode != base || pending.isNotEmpty) {
      throw StateError('CATALOG_CURRENCY_RECONCILIATION_REQUIRED');
    }
  }

  Future<ProductCreateResult> create(ProductEntity p, {int? actorId}) async {
    await assertCatalogPricing(p);
    final online = await _cloudSync.isSyncEnabled();

    final allowsCreation = await _licenseService.prepareCreationCheck(
      'products',
    );
    final map = p.toMap()..remove('id');
    map['sync_status'] = 'pending';
    map['updated_at'] = DateTime.now().toUtc().toIso8601String();
    final branchMode = await StockPerBranch.enabled();
    final branchId = await StockPerBranch.activeBranchId();
    if (branchMode && branchId == null) {
      throw StateError('BRANCH_RECONCILIATION_REQUIRED');
    }
    map['initial_stock_mode'] = branchMode ? 'branch' : 'global';
    map['initial_stock_branch_id'] = branchId;
    map['initial_stock_shop_id'] = await _cloudSync.getLinkedShopId();
    map['initial_stock_quantity'] = p.stockQty;
    final id = await _db.db.transaction<int?>((txn) async {
      final base =
          (await txn.query(
            'shop_profile',
            columns: ['base_currency'],
            limit: 1,
          )).single['base_currency'];
      if (p.currencyCode != base) throw StateError('CATALOG_CURRENCY_CHANGED');
      final rows = await txn.rawQuery(
        'SELECT COUNT(*) AS cnt FROM products WHERE is_active = 1',
      );
      if (p.isActive && !await allowsCreation(rows.first['cnt'] as int)) {
        return null;
      }
      await InventoryLedger.begin(
        txn,
        kind: 'opening',
        reason: 'product_created',
        actorId: actorId,
        branchId: branchId,
        shopId: map['initial_stock_shop_id'] as String?,
      );
      final created = await txn.insert('products', map);
      await InventoryLedger.end(txn);
      return created;
    });
    if (id == null) return const ProductCreateResult.limitReached();
    _invalidateCache();

    if (online) {
      final result = await _cloudSync.pushProductToCloud(id);
      return ProductCreateResult.ok(id, cloudPending: !result.success);
    }
    return ProductCreateResult.ok(id);
  }

  Future<void> update(
    ProductEntity p, {
    int? actorId,
    String reason = 'product_edit',
  }) async {
    await assertCatalogPricing(p);
    final stored = await _db.db.query(
      'products',
      where: 'id = ?',
      whereArgs: [p.id],
      limit: 1,
    );
    if (stored.isNotEmpty) {
      await assertCatalogPricing(ProductEntity.fromMap(stored.first));
    }
    final map = p.toMap()..remove('id');
    map['sync_status'] = 'pending';
    map['updated_at'] = DateTime.now().toUtc().toIso8601String();
    final online = await _cloudSync.isSyncEnabled();
    final allowsCreation = await _licenseService.prepareCreationCheck(
      'products',
    );
    final branchMode = await StockPerBranch.enabled();
    final branchId = await StockPerBranch.activeBranchId();
    final shopId = await _cloudSync.getLinkedShopId();
    final actorUid =
        shopId == null ? null : await _cloudSync.cachedCloudActorForIntent();
    await _db.db.transaction((txn) async {
      final existing = await txn.query(
        'products',
        where: 'id = ?',
        whereArgs: [p.id],
        limit: 1,
      );
      if (p.isActive &&
          existing.isNotEmpty &&
          existing.first['is_active'] != 1) {
        final count =
            (await txn.rawQuery(
                  'SELECT COUNT(*) AS cnt FROM products WHERE is_active = 1',
                )).first['cnt']
                as int;
        if (!await allowsCreation(count)) {
          throw StateError('PRODUCT_LIMIT_REACHED');
        }
      }
      if (shopId == null &&
          existing.isNotEmpty &&
          (existing.single['cloud_id'] as String?)?.isNotEmpty != true &&
          (existing.single['stock_qty'] as num).toDouble() != p.stockQty) {
        final sales = await txn.rawQuery(
          "SELECT 1 FROM order_items i JOIN orders o ON o.id=i.order_id WHERE i.product_id=? AND o.stock_applied=1 LIMIT 1",
          [p.id],
        );
        final receipts = await txn.query(
          'purchases',
          columns: ['items'],
          where: "status='received'",
        );
        final hasReceipt = receipts.any(
          (row) => (jsonDecode(row['items'] as String) as List).any(
            (raw) => (raw as Map)['localId'] == p.id,
          ),
        );
        if (sales.isEmpty && !hasReceipt) {
          map['initial_stock_quantity'] = p.stockQty;
        } else {
          await txn.insert('app_settings', {
            'key': 'cloud_initial_stock_review_${p.id}',
            'value': 'STOCK_RECONCILIATION_REQUIRED',
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      await InventoryLedger.begin(
        txn,
        kind: 'adjustment',
        reason: reason,
        actorId: actorId,
        reference: 'product:${p.id}',
        branchId: branchId,
        shopId: shopId,
      );
      await txn.update('products', map, where: 'id = ?', whereArgs: [p.id]);
      if (shopId != null &&
          existing.isNotEmpty &&
          (existing.single['stock_qty'] as num).toDouble() != p.stockQty) {
        await StockCountIntents.capture(
          txn,
          productId: p.id,
          shopId: shopId,
          branchId: branchId ?? '',
          branchMode: branchMode,
          actorUid: actorUid,
          quantity: p.stockQty,
        );
      }
      await InventoryLedger.end(txn);
    });
    _invalidateCache();

    if (online) {
      await _cloudSync.pushProductToCloud(p.id);
    }
  }

  /// Bulk create-or-update from validated CSV rows (see parseProductCsv).
  /// A row matches an existing product by SKU, else by barcode; anything
  /// unmatched is created. Category/brand names are matched
  /// case-insensitively and created on the fly if new. Goes through the
  /// normal [create]/[update] paths - so pending sync status, license and
  /// plan limits, and cloud push all behave exactly as if each product
  /// were added by hand. A bad row is recorded and skipped, never allowed
  /// to abort the rest of the import.
  Future<ProductCsvImportSummary> importCsvRows(
    List<ProductCsvRow> rows, {
    int? actorId,
    void Function(int done, int total)? onProgress,
  }) async {
    final profile = await _db.db.query('shop_profile', limit: 1);
    final baseCurrency =
        profile.isEmpty
            ? 'USD'
            : (profile.first['base_currency'] as String? ?? 'USD');

    if (rows.any(
      (row) => row.sourceCurrency != null && row.sourceCurrency != baseCurrency,
    )) {
      throw StateError('CATALOG_CURRENCY_CHANGED');
    }
    final categoryIds = {
      for (final c in await listCategories()) c.name.toLowerCase(): c.id,
    };
    final brandIds = {
      for (final b in await listBrands()) b.name.toLowerCase(): b.id,
    };

    Future<int?> resolveCategory(String? name) async {
      if (name == null) return null;
      final key = name.toLowerCase();
      final existing = categoryIds[key];
      if (existing != null) return existing;
      final id = await createCategory(name);
      categoryIds[key] = id;
      unawaited(_cloudSync.pushCategoryToCloud(id));
      return id;
    }

    Future<int?> resolveBrand(String? name) async {
      if (name == null) return null;
      final key = name.toLowerCase();
      final existing = brandIds[key];
      if (existing != null) return existing;
      final id = await createBrand(name);
      brandIds[key] = id;
      unawaited(_cloudSync.pushBrandToCloud(id));
      return id;
    }

    var created = 0, updated = 0, skipped = 0;
    var limitReached = false;
    final errors = <String>[];

    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      try {
        final categoryId = await resolveCategory(row.categoryName);
        final brandId = await resolveBrand(row.brandName);

        List<Map<String, Object?>> match = const [];
        if (row.sku != null) {
          match = await _db.db.query(
            'products',
            where: 'sku = ?',
            whereArgs: [row.sku],
            limit: 1,
          );
        }
        if (match.isEmpty && row.barcode != null) {
          match = await _db.db.query(
            'products',
            where: 'barcode = ?',
            whereArgs: [row.barcode],
            limit: 1,
          );
        }

        if (match.isNotEmpty) {
          final existing = ProductEntity.fromMap(match.first);
          await update(
            existing.copyWith(
              name: row.name,
              sellPrice: row.sellPrice,
              costPrice: row.costPrice,
              discountPrice: row.discountPrice,
              stockQty: row.stockQty,
              barcode: row.barcode,
              description: row.description,
              categoryId: categoryId,
              brandId: brandId,
              pricingMethod: row.pricingMethod,
              unit: row.unit,
              isActive: row.isActive,
            ),
            actorId: actorId,
            reason: 'csv_import',
          );
          updated++;
        } else {
          final result = await create(
            ProductEntity(
              id: 0,
              name: row.name,
              // SKU is NOT NULL + UNIQUE: fall back to the barcode, then to
              // a generated one, so a file with no SKU column still imports.
              sku:
                  row.sku ??
                  row.barcode ??
                  'IMP-${DateTime.now().millisecondsSinceEpoch}-${row.rowNumber}',
              barcode: row.barcode ?? '',
              costPrice: row.costPrice ?? 0,
              sellPrice: row.sellPrice ?? 0,
              discountPrice: row.discountPrice,
              stockQty: row.stockQty ?? 0,
              lowStockThreshold: 5,
              currencyCode: baseCurrency,
              categoryId: categoryId,
              brandId: brandId,
              description: row.description,
              isActive: row.isActive ?? true,
              pricingMethod: row.pricingMethod ?? 'fixed',
              unit: row.unit,
            ),
            actorId: actorId,
          );
          if (result.limitReached) {
            limitReached = true;
            break;
          }
          created++;
        }
      } catch (e) {
        skipped++;
        final message = '$e';
        errors.add(
          'Row ${row.rowNumber}: '
          '${message.contains('UNIQUE') ? "SKU is already used by another product" : message}',
        );
      }
      onProgress?.call(i + 1, rows.length);
    }

    return ProductCsvImportSummary(
      created: created,
      updated: updated,
      skipped: skipped,
      errors: errors,
      limitReached: limitReached,
    );
  }

  Future<void> adjustStock(int productId, double delta) async {
    await _db.db.rawUpdate(
      'UPDATE products SET stock_qty = stock_qty + ? WHERE id = ?',
      [delta, productId],
    );
    _invalidateCache();
  }

  Future<List<ProductEntity>> lowStockProducts() async {
    final rows = await _db.db.rawQuery(
      'SELECT * FROM products WHERE stock_qty <= low_stock_threshold AND is_active = 1',
    );
    return rows.map(ProductEntity.fromMap).toList();
  }

  /// Deactivating never used to mark the row 'pending' - meaning it was
  /// silently invisible to both the immediate push below and the
  /// background pushAllLocalProductEdits (which only ever looks at
  /// 'pending' rows), so a deactivated product stayed "active" in
  /// Firestore/web/mobile indefinitely. Now behaves like create/update:
  /// marks pending, and if linked, pushes right away.
  Future<void> deactivate(int id) async {
    await _db.db.update(
      'products',
      {
        'is_active': 0,
        'sync_status': 'pending',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _invalidateCache();

    if (await _cloudSync.isSyncEnabled()) {
      await _cloudSync.pushProductToCloud(id);
    }
  }
}
