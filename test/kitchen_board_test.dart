import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/utils/restaurant.dart';

void main() {
  const bar = KitchenStation('bar', 'Bar', ['drinks']);
  const grill = KitchenStation('grill', 'Grill', ['meat']);
  const lines = <KitchenItem>[
    (name: 'Lemonade', qty: 2, note: '', categoryId: 'drinks'),
    (name: 'Burger', qty: 1, note: 'no onions', categoryId: 'meat'),
    (name: 'Fries', qty: 1, note: '', categoryId: null),
  ];

  test('a station sees its lines; other takes what no station makes', () {
    expect(kitchenLinesFor(lines, const [bar, grill], 'all').length, 3);
    expect(kitchenLinesFor(lines, const [bar, grill], 'bar').single.name, 'Lemonade');
    expect(kitchenLinesFor(lines, const [bar, grill], 'grill').single.note, 'no onions');
    expect(kitchenLinesFor(lines, const [bar, grill], 'other').single.name, 'Fries');
    expect(kitchenLinesFor(lines, const [], 'bar').length, 3);
  });

  test('orders move on as on the web and the phone', () {
    expect(nextKitchenStatus('pending'), 'preparing');
    expect(nextKitchenStatus('confirmed'), 'preparing');
    expect(nextKitchenStatus('preparing'), 'ready');
    expect(nextKitchenStatus('ready'), 'delivered');
    expect(nextKitchenStatus('delivered'), isNull);
  });
}
