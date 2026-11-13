// Exercises the real, shipped weight-based-product code paths end to end
// against a real (temp, isolated) SQLite database: ScaleBarcodeParser,
// AppDatabase's actual migration/seed logic, and ProductService's real
// findByScannedCode/create/adjustStock methods. No mocking of business
// logic - only path_provider is faked, so AppDatabase.instance.init()
// writes to an isolated temp directory instead of the real app-support
// path, and every other class here is the literal file that ships in lib/.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/scale_barcode_parser.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_weight_test_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    await AppDatabase.instance.db.update('shop_profile', {'base_currency': 'LBP'}, where: 'id=1');
    // Shops using LBP must add it as a currency before pricing products in
    // it (products.currency_code is a real FK to currencies.code) - mirrors
    // what a real shop would do in Settings > Currencies first.
    await AppDatabase.instance.db.insert('currencies', {
      'code': 'LBP',
      'name': 'Lebanese Pound',
      'symbol': 'LBP',
      'rate_to_base': 90000.0,
    });
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('ScaleBarcodeParser (pure logic)', () {
    test('decodes the shipped default config correctly - Halloumi scenario', () {
      const config = ScaleBarcodeConfig(); // enabled default-off, but parse() doesn't care
      // prefix "20" + plu "00123" + weight "00446" (grams, valueDecimals=0) + check "7"
      final result = ScaleBarcodeParser.parse('2000123004467', config);
      expect(result, isNotNull);
      expect(result!.plu, '00123');
      expect(result.weightKg, closeTo(0.446, 1e-9));
      expect(result.decodedPrice, isNull);
    });

    test('rejects a code with an unconfigured prefix', () {
      const config = ScaleBarcodeConfig();
      expect(ScaleBarcodeParser.parse('9900123004467', config), isNull);
    });

    test('rejects the wrong total length', () {
      const config = ScaleBarcodeConfig();
      expect(ScaleBarcodeParser.parse('200012300446', config), isNull);
    });

    test('price mode decodes the value as a plain currency amount', () {
      const config = ScaleBarcodeConfig(valueType: 'price');
      // "20" + plu "00123" + price "08028" (0 decimals -> 8028) + check "0"
      final result = ScaleBarcodeParser.parse('2000123080280', config);
      expect(result!.decodedPrice, closeTo(8028, 1e-9));
      expect(result.weightKg, isNull);
    });
  });

  group('ProductService.findByScannedCode (real AppDatabase + real SQL)', () {
    test('decodes a scale barcode and matches the weight-based product', () async {
      final products = ProductService(CloudSyncService());

      // Configure this (temp, isolated) shop for scale barcodes.
      await AppDatabase.instance.db.update(
        'shop_profile',
        {
          'scale_barcode_config': jsonEncode(
            const ScaleBarcodeConfig(enabled: true).toJson(),
          ),
        },
        where: 'id = 1',
      );

      final createResult = await products.create(
        const ProductEntity(
          id: 0,
          name: 'Halloumi Cheese',
          sku: '00123',
          barcode: '00123', // short PLU, not a full scale code
          costPrice: 120000,
          sellPrice: 180000, // LBP per kg
          stockQty: 5.0, // kg on hand
          lowStockThreshold: 1.0,
          currencyCode: 'LBP',
          pricingMethod: 'weight',
          unit: 'kg',
        ),
      );
      expect(createResult.limitReached, isFalse);
      final productId = createResult.id!;

      final match = await products.findByScannedCode('2000123004467');

      expect(match, isNotNull, reason: 'scale barcode should decode and match Halloumi');
      expect(match!.product.id, productId);
      expect(match.product.name, 'Halloumi Cheese');
      expect(match.product.pricingMethod, 'weight');
      expect(match.decodedWeightKg, closeTo(0.446, 1e-9));

      final lineTotal = match.decodedWeightKg! * match.product.sellPrice;
      expect(lineTotal, closeTo(80280, 1e-6)); // 0.446 kg * 180,000 LBP/kg

      // Stock deduction (fractional, as a real checkout would do).
      await products.adjustStock(productId, -match.decodedWeightKg!);
      final after = await products.findByBarcode('00123');
      expect(after!.stockQty, closeTo(5.0 - 0.446, 1e-9));
    });

    test('exact-barcode match still works for an ordinary fixed-price product '
        '(regression: the new scale-decode fallback must not break this)', () async {
      final products = ProductService(CloudSyncService());
      final createResult = await products.create(
        const ProductEntity(
          id: 0,
          name: 'Coca-Cola 330ml',
          sku: 'COKE330',
          barcode: '5901234123457',
          costPrice: 20000,
          sellPrice: 35000,
          stockQty: 24,
          lowStockThreshold: 6,
          currencyCode: 'LBP',
        ),
      );

      final match = await products.findByScannedCode('5901234123457');
      expect(match, isNotNull);
      expect(match!.product.id, createResult.id);
      expect(match.decodedWeightKg, isNull, reason: 'ordinary exact match, no decoding involved');
    });

    test('an unconfigured/disabled shop never falls through to the decoder', () async {
      final products = ProductService(CloudSyncService());
      await products.create(
        const ProductEntity(
          id: 0,
          name: 'Halloumi Cheese',
          sku: '00123',
          barcode: '00123',
          costPrice: 120000,
          sellPrice: 180000,
          stockQty: 5.0,
          lowStockThreshold: 1.0,
          currencyCode: 'LBP',
          pricingMethod: 'weight',
          unit: 'kg',
        ),
      );

      // scale_barcode_config left at its NULL default (never configured).
      final match = await products.findByScannedCode('2000123004467');
      expect(match, isNull);
    });
  });
}
