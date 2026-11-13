import '../services/review_link.dart';

/// Match imported cloud IDs and native POS IDs without deleting unrelated
/// local records (including records that have never reached the cloud).
List<int> deletedLocalOrderIds(
  List<Map<String, Object?>> orders,
  Set<String> deletedCloudIds,
) => [
  for (final order in orders)
    if (order['id'] is int &&
        deletedCloudIds.contains(
          (order['cloud_id'] as String?)?.isNotEmpty == true
              ? order['cloud_id'] as String
              : ReviewLink.cloudOrderId(
                order['id'] as int,
                order['created_at'] as String? ?? '',
              ),
        ))
      order['id'] as int,
];
