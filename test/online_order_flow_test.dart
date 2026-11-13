import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('delivery orders go ready, on the way, delivered', () {
    expect(nextOnlineStatus('ready', orderType: 'delivery'), 'on_the_way');
    expect(nextOnlineStatus('on_the_way', orderType: 'delivery'), 'delivered');
    expect(nextOnlineStatus('ready', orderType: 'takeaway'), 'delivered');
    expect(nextOnlineStatus('ready'), 'delivered');
  });

  test('the customer closes an order on its way when tracking is on', () {
    expect(
      nextOnlineStatus(
        'on_the_way',
        orderType: 'delivery',
        customerConfirms: true,
      ),
      isNull,
    );
    expect(
      awaitsCustomer('on_the_way', 'delivery', customerConfirms: true),
      isTrue,
    );
    expect(
      awaitsCustomer('on_the_way', 'delivery', customerConfirms: false),
      isFalse,
    );
  });
}
