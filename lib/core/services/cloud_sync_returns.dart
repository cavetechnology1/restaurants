part of 'legacy_shops_protocol.dart';

extension CloudReturns on LegacyShopsProtocol {
  static const returnProtocol = 'idempotent-order-returns-v1';

  /// Only a fresh callable response can unlock migration of local credits.
  Future<bool> _verifyReturnProtocol() async {
    final shop = await getLinkedShopId(),
        actor = await cachedCloudActorForIntent();
    if (shop == null || actor == null) return false;
    try {
      final result = await _callFunction('getShopCapacity', {'shopId': shop});
      if (await getLinkedShopId() != shop ||
          await cachedCloudActorForIntent() != actor ||
          !(result['supportedReturnProtocols'] as List? ?? []).contains(
            returnProtocol,
          )) {
        return false;
      }
      await _prefs.setString(
        'return_protocol_verified',
        jsonEncode([shop, actor, returnProtocol]),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _hasVerifiedReturnProtocol() async =>
      await _prefs.getString('return_protocol_verified') ==
      jsonEncode([
        await getLinkedShopId(),
        await cachedCloudActorForIntent(),
        returnProtocol,
      ]);

  Future<Map<String, dynamic>> _returnCall(
    String name,
    Map<String, dynamic> data,
  ) async {
    if (![
          'previewOrderReturn',
          'recordOrderReturn',
          'readOrderReturns',
          'resolveOrderReturn',
        ].contains(name) ||
        data['shopId'] != await getLinkedShopId() ||
        data['expectedActorUid'] != await cachedCloudActorForIntent()) {
      throw StateError('RETURN_ACCOUNT_CHANGED');
    }
    final result = await _callFunction(name, data);
    if (data['shopId'] != await getLinkedShopId() ||
        data['expectedActorUid'] != await cachedCloudActorForIntent()) {
      throw StateError('RETURN_ACCOUNT_CHANGED');
    }
    return result;
  }

  Future<CloudSyncResult> syncSaleReturns() async {
    if (!await isSyncEnabled()) {
      return const CloudSyncResult(success: true, count: 0);
    }
    if (!await verifyReturnProtocol()) {
      final pending = await _db.db.query(
        'return_sync',
        where: "canonical_id IS NULL AND status<>'cancelled'",
        limit: 1,
      );
      if (pending.isEmpty &&
          !await SaleReturnService.hasUnconfirmedLocalReturns(_db.db)) {
        return const CloudSyncResult(success: true, count: 0);
      }
      return const CloudSyncResult(
        success: false,
        error: 'RETURN_BACKEND_REQUIRED',
      );
    }
    try {
      final count = await SaleReturnService(cloud: this).synchronize();
      return CloudSyncResult(success: true, count: count);
    } catch (e) {
      return CloudSyncResult(success: false, count: 0, error: '$e');
    }
  }
}
