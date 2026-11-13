// Discount-code math shared by the POS checkout coupon flow and the new
// license/subscription discount-code field, plus CloudSyncService's
// not-signed-in / no-shop guards of the shop subscription calls - against
// a real temp database, no network involved.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

DiscountCode _percent(num value, {num? maxDiscountAmount, num minAmount = 0}) => DiscountCode(
  id: 'd1',
  code: 'SAVE',
  type: 'percentage',
  value: value,
  minAmount: minAmount,
  maxDiscountAmount: maxDiscountAmount,
);

void main() {
  group('DiscountCode (shared math - checkout coupon and license discount both use this)', () {
    test('percentage discount', () {
      expect(_percent(10).calculateDiscount(200), 20);
    });

    test('percentage discount is capped at maxDiscountAmount', () {
      expect(_percent(50, maxDiscountAmount: 30).calculateDiscount(200), 30);
    });

    test('fixed amount discount never exceeds the price itself', () {
      final code = DiscountCode(id: 'd2', code: 'FIXED', type: 'fixed_amount', value: 500);
      expect(code.calculateDiscount(50), 50);
    });

    test('below minAmount, no discount applies', () {
      expect(_percent(10, minAmount: 100).calculateDiscount(50), 0);
    });

    test('an inactive code discounts nothing', () {
      final code = DiscountCode(id: 'd3', code: 'X', value: 10, isActive: false);
      expect(code.isValid(), isFalse);
      expect(code.calculateDiscount(100), 0);
    });

    test('respects start/end dates and usage limit', () {
      final now = DateTime.now();
      final notYet = DiscountCode(
        id: 'd4', code: 'X', value: 10,
        startDate: now.add(const Duration(days: 1)),
      );
      expect(notYet.isValid(), isFalse);

      final expired = DiscountCode(
        id: 'd5', code: 'X', value: 10,
        endDate: now.subtract(const Duration(days: 1)),
      );
      expect(expired.isValid(), isFalse);

      final usedUp = DiscountCode(id: 'd6', code: 'X', value: 10, usageLimit: 5, usageCount: 5);
      expect(usedUp.isValid(), isFalse);
    });
  });

  group('CloudSyncService license-purchase discount plumbing (no session)', () {
    late Directory tempDir;
    late CloudSyncService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('cave_restaurants_pos_license_discount_');
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      await AppDatabase.instance.init();
      await PreferencesService().ensureTable();
      service = CloudSyncService();
    });

    tearDown(() async {
      await AppDatabase.instance.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('fetchGlobalDiscountCode refuses to guess without a signed-in session', () async {
      final result = await service.fetchGlobalDiscountCode('SAVE10');
      expect(result.found, isFalse);
      expect(result.code, isNull);
      expect(result.error, isNotNull);
    });

    test('paying for a shop plan with a discount code still requires sign-in first', () async {
      await expectLater(
        service.createShopPlanPayment(
          shopId: 'shop1',
          planId: 'plan1',
          discountCodeId: 'some-code-id',
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('with no shop linked there is no license to fetch, and nothing is guessed', () async {
      final result = await service.fetchShopLicenseToken();
      expect(result.hasLicense, isFalse);
      expect(result.token, isNull);
    });

    test('sync is never allowed without a license, even if the switch is on', () async {
      await service.enableSync();
      expect(await service.isPosSyncEnabled(), isFalse);
      expect(await service.isSyncEnabled(), isFalse);
    });
  });
}
