// The subscription invoice builds as a real PDF in English and Arabic,
// with and without a discount - the same content the web and mobile show.
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/subscription_invoice.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final paid = ShopPayment(
    id: 'AbCdEf123456',
    amount: 24.99,
    originalAmount: 29.99,
    discountAmount: 5,
    discountCode: 'WELCOME5',
    currency: 'USD',
    status: 'paid',
    method: 'whish',
    planId: 'p1',
    createdAt: DateTime(2026, 9, 27, 10),
    paidAt: DateTime(2026, 9, 27, 10, 5),
  );

  for (final arabic in [false, true]) {
    test('invoice builds (${arabic ? 'ar' : 'en'})', () async {
      final bytes = await buildSubscriptionInvoicePdf(
        payment: paid,
        billTo: const InvoiceBillTo(
          shopName: 'متجر الزاوية Corner Shop',
          email: 'rita@example.com',
          phone: '+961 70 123 456',
        ),
        planName: arabic ? 'الخطة الكاملة' : 'Full plan',
        arabic: arabic,
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(bytes.length, greaterThan(5000));
    });
  }

  test('an LBP cash payment without a discount builds', () async {
    final bytes = await buildSubscriptionInvoicePdf(
      payment: ShopPayment(
        id: 'x1',
        amount: 900000,
        currency: 'LBP',
        status: 'paid',
        method: 'cash',
      ),
      billTo: const InvoiceBillTo(shopName: 'Corner Shop'),
      planName: 'Basic',
      arabic: true,
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });
}
