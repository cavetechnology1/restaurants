import 'legacy_shops_protocol.dart'
    show CloudPushResult, CloudSyncResult, SyncProgressCallback;

/// Operational services depend only on this port. The normal provider supplies
/// the permanently closed facade; retained protocol qualification injects its
/// isolated implementation without changing free offline data ownership.
abstract interface class CloudOperationalPort {
  Future<bool> isSyncEnabled();
  Future<String?> getLinkedShopId();
  Future<String?> cachedCloudActorForIntent();
  Future<CloudPushResult> pushProductToCloud(int id);
  Future<CloudPushResult> pushCustomerToCloud(int id);
  Future<bool> pushCategoryToCloud(int id);
  Future<bool> pushBrandToCloud(int id);
  Future<void> deleteCustomerFromCloud(String cloudId, String shopId);
  Future<CloudSyncResult> syncProductsFromCloud({
    SyncProgressCallback? onProgress,
  });
  Future<bool> verifyReturnProtocol();
  Future<Map<String, dynamic>> callReturnFunction(
    String name,
    Map<String, dynamic> data,
  );
}
