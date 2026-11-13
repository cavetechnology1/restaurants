// Real-code tests for desktop bulk product CSV: the pure parser/exporter and
// the import path against a real temp SQLite database (only path_provider is
// faked so the DB lands in an isolated temp dir).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/utils/product_csv.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  group('parseProductCsv (pure)', () {
    test('parses the generated template back into one valid weight row', () {
      final parsed = parseProductCsv(generateProductCsvTemplate());
      expect(parsed.missingColumns, isEmpty);
      expect(parsed.errors, isEmpty);
      expect(parsed.rows, hasLength(1));
      final row = parsed.rows.single;
      expect(row.name, 'Halloumi Cheese');
      expect(row.sellPrice, 9.5);
      expect(row.costPrice, 6.0);
      expect(row.pricingMethod, 'weight');
      expect(row.unit, 'kg');
      expect(row.barcode, '00123'); // leading zeros must survive
    });

    test('reports missing required columns and imports nothing', () {
      final parsed = parseProductCsv('name,sku\nApple,A1\n');
      expect(parsed.missingColumns, ['price']);
      expect(parsed.rows, isEmpty);
    });

    test('bad rows are reported with their spreadsheet row number, good rows kept', () {
      final parsed = parseProductCsv(
        'name,price,cost_price\n'
        'Good,5,3\n'
        'BadPrice,abc,1\n'
        ',4,1\n'
        'NegCost,4,-1\n',
      );
      expect(parsed.rows.map((r) => r.name), ['Good']);
      expect(parsed.errors, hasLength(3));
      expect(parsed.errors[0], startsWith('Row 3:'));
      expect(parsed.errors[1], startsWith('Row 4:'));
      expect(parsed.errors[2], startsWith('Row 5:'));
    });

    test('handles BOM, semicolon delimiter and decimal commas', () {
      final parsed = parseProductCsv('${kCsvBom}name;price\nWater;1,25\n');
      expect(parsed.errors, isEmpty);
      expect(parsed.rows.single.sellPrice, 1.25);
    });

    test('rejects discount >= price and bad pricing_method/unit', () {
      final parsed = parseProductCsv(
        'name,price,discount_price,pricing_method,unit\n'
        'A,5,6,fixed,\n'
        'B,5,,by-weight,\n'
        'C,5,,weight,stone\n',
      );
      expect(parsed.rows, isEmpty);
      expect(parsed.errors, hasLength(3));
    });

    test('weight rows default the unit to kg', () {
      final parsed = parseProductCsv('name,price,pricing_method\nCheese,9,weight\n');
      expect(parsed.rows.single.unit, 'kg');
    });
  });

  group('importCsvRows (real database)', () {
    late Directory tempDir;
    late ProductService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('cave_restaurants_csv_test_');
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      await AppDatabase.instance.init();
      await PreferencesService().ensureTable();
      ProductService.invalidateGlobalCache();
      service = ProductService(CloudSyncService());
    });

    tearDown(() async {
      await AppDatabase.instance.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('creates products, categories and brands; re-import updates by SKU', () async {
      final first = parseProductCsv(
        'name,price,cost_price,stock_quantity,sku,category,brand,pricing_method,unit\n'
        'Cheese,9.5,6,20,CH-1,Dairy,Baladi,weight,kg\n'
        'Water,1,0.5,100,WT-1,Drinks,,fixed,\n',
      );
      final r1 = await service.importCsvRows(first.rows);
      expect(r1.created, 2);
      expect(r1.updated, 0);
      expect(r1.errors, isEmpty);

      var all = await service.listProducts(activeOnly: false);
      expect(all, hasLength(2));
      final cheese = all.firstWhere((p) => p.sku == 'CH-1');
      expect(cheese.pricingMethod, 'weight');
      expect(cheese.unit, 'kg');
      expect(cheese.costPrice, 6);
      expect(cheese.categoryId, isNotNull);
      expect(cheese.brandId, isNotNull);
      expect((await service.listCategories()).map((c) => c.name),
          containsAll(['Dairy', 'Drinks']));

      // Second import: same SKU with only a new price - must update, not
      // duplicate, and must not blank cost/stock that the file omitted.
      final second = parseProductCsv('name,price,sku\nCheese,11,CH-1\n');
      final r2 = await service.importCsvRows(second.rows);
      expect(r2.created, 0);
      expect(r2.updated, 1);

      all = await service.listProducts(activeOnly: false);
      expect(all, hasLength(2));
      final updated = all.firstWhere((p) => p.sku == 'CH-1');
      expect(updated.sellPrice, 11);
      expect(updated.costPrice, 6);
      expect(updated.stockQty, 20);
      expect(updated.pricingMethod, 'weight');
    });

    test('rows without SKU still import (SKU falls back to barcode)', () async {
      final parsed = parseProductCsv('name,price,barcode\nGum,0.5,12345\n');
      final r = await service.importCsvRows(parsed.rows);
      expect(r.created, 1);
      final all = await service.listProducts(activeOnly: false);
      expect(all.single.sku, '12345');
    });

    test('export -> import round trip preserves the data', () async {
      await service.importCsvRows(
        parseProductCsv(
          'name,price,cost_price,sku,barcode,category\n'
          'Tea,3,1.5,T-1,999,Drinks\n',
        ).rows,
      );
      final products = await service.listProducts(activeOnly: false);
      final categories = await service.listCategories();
      final csv = exportProductsToCsv(
        products,
        categoryNamesById: {for (final c in categories) c.id: c.name},
        baseCurrency: 'USD',
      brandNamesById: const {},
      );
      final reparsed = parseProductCsv(csv, expectedCurrency: 'USD');
      expect(reparsed.errors, isEmpty);
      final row = reparsed.rows.single;
      expect(row.name, 'Tea');
      expect(row.sellPrice, 3);
      expect(row.costPrice, 1.5);
      expect(row.categoryName, 'Drinks');
    });
  });
}
