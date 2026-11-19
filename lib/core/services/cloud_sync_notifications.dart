part of 'legacy_shops_protocol.dart';

/// The shop's notifications (shops/{id}/notifications), made by the server
/// when something needs the owner: a customer's order, low stock, a review,
/// a subscription ending. Read here for the bell; the owner marks them read
/// or clears them. Needs internet.
extension CloudSyncNotifications on LegacyShopsProtocol {
  /// The latest 30, newest first; null when they can't be reached.
  Future<List<ShopNotification>?> fetchNotifications() async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return null;
    try {
      final res = await _post(
        Uri.parse('${LegacyShopsProtocol._firestoreBase}/shops/$shopId:runQuery'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'structuredQuery': {
            'from': [
              {'collectionId': 'notifications'},
            ],
            'orderBy': [
              {
                'field': {'fieldPath': 'createdAt'},
                'direction': 'DESCENDING',
              },
            ],
            'limit': 30,
          },
        }),
      );
      if (res.statusCode != 200) return null;
      return [
        for (final entry in jsonDecode(res.body) as List<dynamic>)
          if ((entry as Map<String, dynamic>)['document'] != null)
            ShopNotification.fromFields(
              (entry['document']['name'] as String).split('/').last,
              decodeFirestoreFields(
                entry['document']['fields'] as Map<String, dynamic>?,
              ),
            ),
      ];
    } catch (_) {
      return null;
    }
  }

  Future<void> markNotificationsRead(Iterable<String> ids) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return;
    for (final id in ids) {
      await _patch(
        Uri.parse(
          '${LegacyShopsProtocol._firestoreBase}/shops/$shopId/notifications/$id?'
          '${firestoreUpdateMask(['readAt'])}',
        ),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'fields': encodeFirestoreFields({'readAt': DateTime.now()}),
        }),
      );
    }
  }

  Future<void> clearNotifications(Iterable<String> ids) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return;
    for (final id in ids) {
      await _delete(
        Uri.parse(
          '${LegacyShopsProtocol._firestoreBase}/shops/$shopId/notifications/$id',
        ),
        headers: {'Authorization': 'Bearer $token'},
      );
    }
  }

  /// The kinds of notification the owner turned off (shop.notificationsMuted).
  Future<Map<String, bool>?> fetchNotificationMutes() async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return null;
    final shop = await _getDoc('shops/$shopId', token);
    if (shop == null) return null;
    final raw = decodeFirestoreValue(shop['notificationsMuted']);
    return {
      if (raw is Map)
        for (final e in raw.entries)
          if (e.value is bool) '${e.key}': e.value as bool,
    };
  }

  /// Turns one kind of notification on or off for the shop.
  Future<bool> setNotificationMuted(String type, bool muted) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return false;
    final res = await _patch(
      Uri.parse(
        '${LegacyShopsProtocol._firestoreBase}/shops/$shopId?'
        '${firestoreUpdateMask(['notificationsMuted.$type'])}',
      ),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({
        'fields': encodeFirestoreFields({
          'notificationsMuted': {type: muted},
        }),
      }),
    );
    return res.statusCode == 200;
  }

  /// Records this till (shops/{id}/tills/{tillId}): its name, branch and when
  /// it last synced and what is still waiting, so the owner sees on the web
  /// and the phone how fresh the in-store sales are. Best effort.
  Future<void> reportTillSync({
    required String tillId,
    required String name,
    String? branchId,
    String? branchName,
    required int pendingCount,
    required String appVersion,
  }) async {
    try {
      final token = await _getValidToken();
      final shopId = await getLinkedShopId();
      if (token == null || shopId == null) return;
      // Match the existing Shops till allowlist. Sync diagnostics stay local;
      // extra fields cause Firestore to reject the entire heartbeat.
      final fields = {
        'name': name,
        'branchId': branchId ?? '',
        'branchName': branchName ?? '',
        'platform': 'desktop',
        'lastSyncAt': DateTime.now(),
        'pendingCount': pendingCount,
        'appVersion': appVersion,
      };
      final response = await _patch(
        Uri.parse(
          '${LegacyShopsProtocol._firestoreBase}/shops/$shopId/tills/$tillId?'
          '${firestoreUpdateMask(fields.keys)}',
        ),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'fields': encodeFirestoreFields(fields)}),
      );
      if (response.statusCode != 200) {
        debugPrint('[CloudSync] reportTillSync: HTTP ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('[CloudSync] reportTillSync: $e');
    }
  }
}
