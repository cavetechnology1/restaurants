import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/referral.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

ShopPlanOption plan(String id, String name, double price, String cycle) =>
    ShopPlanOption(
      id: id,
      name: name,
      price: price,
      currency: 'USD',
      billingCycle: cycle,
      tier: 'common',
    );

void main() {
  test('same numbers as the web and mobile: POS Desktop yearly saves 17%', () {
    final plans = [
      plan('m', 'POS Desktop', 19.99, 'monthly'),
      plan('y', 'POS Desktop', 199.99, 'yearly'),
      plan('b', 'Business', 399.99, 'yearly'),
    ];
    final s = YearlySavings.of(plans[1], plans)!;
    expect(s.percent, 17);
    expect(s.perMonth, 16.67);
    expect(YearlySavings.of(plans[0], plans), isNull);
    expect(YearlySavings.of(plans[2], plans), isNull);
  });
}
