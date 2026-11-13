import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/utils/shop_notifications.dart';

void main() {
  test('reads a notification from its Firestore fields', () {
    final n = ShopNotification.fromFields('n1', {
      'type': 'new_order',
      'title': {'en': 'New order', 'ar': 'طلب جديد'},
      'body': {'en': 'Sam ordered 2 items'},
      'createdAt': DateTime.utc(2026, 10, 9, 10),
      'readAt': null,
    });
    expect(n.isUnread, isTrue);
    expect(notificationText(n.title, arabic: true), 'طلب جديد');
    // Arabic missing -> falls back to English.
    expect(notificationText(n.body, arabic: true), 'Sam ordered 2 items');
    expect(notificationText(const {}, arabic: false), '');
    expect(notificationKind(n.type), 'orders');
    expect(notificationKind('anything'), 'info');
  });

  test('a read notification is not unread', () {
    final n = ShopNotification.fromFields('n2', {
      'type': 'low_stock',
      'readAt': DateTime.utc(2026, 10, 9),
    });
    expect(n.isUnread, isFalse);
  });

  test('says how long ago in both languages', () {
    final now = DateTime(2026, 10, 9, 12);
    expect(timeAgoLabel(DateTime(2026, 10, 9, 11, 55), arabic: false, now: now), '5m ago');
    expect(timeAgoLabel(DateTime(2026, 10, 9, 9), arabic: true, now: now), 'قبل 3 س');
    expect(timeAgoLabel(null, arabic: false), '');
  });
}
