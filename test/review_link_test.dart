import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/services/review_link.dart';
import 'package:cave_restaurants/core/utils/receipt_text.dart';

void main() {
  test('a sale has the same cloud id as when it is pushed', () {
    expect(
      ReviewLink.cloudOrderId(12, '2026-10-02T09:15:30.000'),
      'pos_12_20261002091530000',
    );
  });

  test(
    'new sales use their saved unique ID and older receipt IDs remain valid',
    () {
      expect(
        ReviewLink.cloudOrderId(1, 'same second', savedId: 'pos-unique-a'),
        'pos-unique-a',
      );
      expect(
        ReviewLink.cloudOrderId(1, 'same second', savedId: 'pos-unique-b'),
        'pos-unique-b',
      );
      expect(
        ReviewLink.cloudOrderId(12, '2026-10-02T09:15:30.000'),
        'pos_12_20261002091530000',
      );
    },
  );

  test('review codes are stable per sale and depend on the secret', () {
    final a = ReviewLink.tokenFor('pos_1_2026', 'secret-1');
    expect(a, ReviewLink.tokenFor('pos_1_2026', 'secret-1'));
    expect(a.length, 24);
    expect(a, isNot(ReviewLink.tokenFor('pos_2_2026', 'secret-1')));
    expect(a, isNot(ReviewLink.tokenFor('pos_1_2026', 'secret-2')));
    expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(a), isTrue);
  });

  test('the receipt asks for a review', () {
    String money(double v) => '\$${v.toStringAsFixed(2)}';
    final text = receiptText(
      arabic: false,
      shopName: 'S',
      items: const [],
      total: 1,
      money: money,
      reviewLink: 'https://x/review/abc',
    );
    expect(text, contains('How was it? Rate us: https://x/review/abc'));
    expect(
      receiptText(
        arabic: true,
        shopName: 'S',
        items: const [],
        total: 1,
        money: money,
        reviewLink: 'L',
      ),
      contains('قيّمنا: L'),
    );
  });
}
