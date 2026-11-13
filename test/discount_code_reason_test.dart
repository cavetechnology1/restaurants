import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/l10n/translations_ar.dart';
import 'package:cave_restaurants/core/l10n/translations_en.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';

void main() {
  test('plan-restricted offers exclude other plans and add-ons with a specific reason', () {
    const c = DiscountCode(id: 'd', code: 'PRO20', value: 20, eligiblePlanIds: ['pro', 'annual']);
    expect(c.invalidReason(planId: 'pro'), isNull);
    expect(c.invalidReason(planId: 'basic'), 'otherPlan');
    expect(c.invalidReason(checkPlan: true), 'otherPlan');
    expect(c.calculateDiscount(100, planId: 'basic'), 0);
    expect(c.calculateDiscount(100, planId: 'annual'), 20);
    expect(DiscountCode.reasonKey('otherPlan'), 'discountCodeOtherPlan');
    expect(translationsEn['discountCodeOtherPlan'], isNotNull);
    expect(translationsAr['discountCodeOtherPlan'], isNotNull);
  });
  final now = DateTime.now();
  DiscountCode code({DateTime? start, DateTime? end, int? limit, int used = 0, bool active = true}) =>
      DiscountCode(
        id: 'd',
        code: 'SAVE',
        value: 10,
        startDate: start,
        endDate: end,
        usageLimit: limit,
        usageCount: used,
        isActive: active,
      );

  test('an expired code says it expired, in both languages', () {
    final reasons = {
      code(end: now.subtract(const Duration(days: 1))): 'discountCodeExpired',
      code(start: now.add(const Duration(days: 1))): 'discountCodeNotStarted',
      code(limit: 1, used: 1): 'discountCodeUsedUp',
      code(active: false): 'discountCodeInactive',
    };
    reasons.forEach((c, key) {
      expect(c.isValid(), isFalse);
      expect(DiscountCode.reasonKey(c.invalidReason()), key);
      expect(translationsEn[key], isNotNull, reason: key);
      expect(translationsAr[key], isNotNull, reason: key);
    });
    expect(code().invalidReason(), isNull);
  });

  test('a personal code works only for its own shop', () {
    const c = DiscountCode(id: 'd', code: 'BACK-7KQ3M', value: 20, forShopId: 'shopA');
    expect(c.invalidReason(forShop: 'shopA'), isNull);
    expect(DiscountCode.reasonKey(c.invalidReason(forShop: 'shopB')), 'discountCodeOtherShop');
    expect(translationsAr['discountCodeOtherShop'], isNotNull);
  });
}
