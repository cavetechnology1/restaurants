import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/review_link.dart';
import 'package:cave_restaurants/core/utils/deleted_orders.dart';

void main() {
  test(
    'matches deleted desktop and imported orders without deleting unsynced or unrelated records',
    () {
      const date = '2026-10-12T10:00:00.000Z';
      final deletedIds = {ReviewLink.cloudOrderId(1, date), 'web-order'};
      final rows = <Map<String, Object?>>[
        {'id': 1, 'created_at': date, 'cloud_id': null},
        {'id': 2, 'created_at': date, 'cloud_id': 'web-order'},
        {'id': 3, 'created_at': date, 'cloud_id': 'keep-order'},
        {'id': 4, 'created_at': '2026-10-12T11:00:00.000Z'},
      ];
      expect(deletedLocalOrderIds(rows, deletedIds), [1, 2]);
      expect(deletedLocalOrderIds(rows, {}), isEmpty);
    },
  );
}
