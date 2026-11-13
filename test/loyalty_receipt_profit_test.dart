import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/services/loyalty_cache.dart';
import 'package:cave_restaurants/core/utils/profit_report.dart';
import 'package:cave_restaurants/core/utils/receipt_text.dart';

String money(double v) => '\$${v.toStringAsFixed(2)}';

void main() {
  group('phone numbers (same rules as the server)', () {
    test('one key for the same number written different ways', () {
      for (final p in [
        '+961 3 123 456',
        '00961 3123456',
        '03 123 456',
        '٠٣١٢٣٤٥٦',
      ]) {
        expect(phoneKey(p), '3123456', reason: p);
      }
      expect(phoneKey('76 123 456'), '76123456');
      expect(phoneKey('12'), isNull);
    });
    test('WhatsApp numbers', () {
      expect(whatsappNumber('03 123 456'), '9613123456');
      expect(whatsappNumber('+33 6 12 34 56 78'), '33612345678');
      expect(whatsappNumber('0096176123456'), '96176123456');
      expect(whatsappNumber(''), '');
    });
  });

  group('receipt text (same as the web)', () {
    test('items, total, change and stamps', () {
      final text = receiptText(
        arabic: false,
        shopName: 'Corner Bakery',
        branchName: 'Hamra',
        number: 'R-12',
        items: const [
          ReceiptTextLine(qty: 2, name: 'Manakish', total: 3),
          ReceiptTextLine(qty: 0.25, name: 'Cheese', total: 2.5),
        ],
        discount: 0.5,
        total: 5,
        paid: 10,
        change: 5,
        money: money,
        loyalty: const ReceiptLoyalty(
          stamps: 4,
          required: 10,
          reward: 'a free coffee',
          link: 'https://x/card/1',
        ),
      );
      expect(text, contains('*Corner Bakery* - Hamra'));
      expect(text, contains('Receipt R-12'));
      expect(text, contains('2 × Manakish  \$3.00'));
      expect(text, contains('0.25 × Cheese  \$2.50'));
      expect(text, contains('Discount: -\$0.50'));
      expect(text, contains('*Total: \$5.00*'));
      expect(text, contains('Paid: \$10.00 · Change: \$5.00'));
      expect(text, contains('⭐ Stamps: 4/10 - 6 more for a free coffee'));
      expect(text, contains('Your card: https://x/card/1'));
      expect(text.endsWith('Thank you!'), isTrue);
    });
    test('Arabic, reward ready, money still due', () {
      final text = receiptText(
        arabic: true,
        shopName: 'مخبز',
        items: const [],
        total: 5,
        paid: 2,
        due: 3,
        money: money,
        loyalty: const ReceiptLoyalty(
          stamps: 10,
          required: 10,
          reward: 'قهوة مجانية',
        ),
      );
      expect(text, contains('المدفوع: \$2.00'));
      expect(text, contains('المتبقي للدفع: \$3.00'));
      expect(text, contains('⭐ مكافأتك جاهزة: قهوة مجانية!'));
    });
  });

  group('loyalty stamps after a sale (same as the server)', () {
    const s = LoyaltySettings(
      enabled: true,
      stampsRequired: 10,
      minOrderAmount: 5,
    );
    test('a stamp per sale over the minimum', () {
      expect(
        LoyaltyCache.stampsAfterSale(
          stamps: 3,
          settings: s,
          total: 8,
          redeemed: false,
        ),
        4,
      );
      expect(
        LoyaltyCache.stampsAfterSale(
          stamps: 3,
          settings: s,
          total: 2,
          redeemed: false,
        ),
        3,
      );
    });
    test('using the reward starts the card again', () {
      expect(
        LoyaltyCache.stampsAfterSale(
          stamps: 10,
          settings: s,
          total: 8,
          redeemed: true,
        ),
        1,
      );
    });
    test('loyalty off: no stamps', () {
      expect(
        LoyaltyCache.stampsAfterSale(
          stamps: 3,
          settings: const LoyaltySettings(),
          total: 50,
          redeemed: false,
        ),
        3,
      );
    });
  });

  group('profit (same rules as the web)', () {
    ProfitLine line(
      int order,
      String p,
      double qty,
      double total,
      double cost, {
      String day = '2026-09-10',
    }) => ProfitLine(
      orderId: order,
      productKey: p,
      productName: p,
      day: day,
      qty: qty,
      lineTotal: total,
      unitCost: cost,
    );

    test('sales, cost, profit and margin', () {
      final r = computeProfit([line(1, 'a', 2, 10, 3)], const {});
      expect(r.sales, 10);
      expect(r.cost, 6);
      expect(r.profit, 4);
      expect(r.margin, closeTo(0.4, 1e-9));
    });
    test('a line without a cost is apart, never pure profit', () {
      final r = computeProfit([
        line(1, 'a', 1, 5, 2),
        line(1, 'b', 1, 8, 0),
      ], const {});
      expect(r.unknownSales, 8);
      expect(r.profit, 3);
      expect(r.margin, closeTo(3 / 5, 1e-9));
    });
    test('order discounts lower sales and profit', () {
      final r = computeProfit([line(1, 'a', 1, 10, 4)], const {1: 2});
      expect(r.sales, 8);
      expect(r.profit, 4);
      expect(r.byProduct.single.profit, 4);
    });
    test('restock suggestion: back to twice the level', () {
      expect(suggestedOrder(3, 5), 7);
      expect(suggestedOrder(0, 2), 4);
      expect(suggestedOrder(9, 2), 1);
    });
  });
}
