part of 'legacy_shops_protocol.dart';

/// Frozen supplier receipts use the canonical, idempotent stock transaction.
extension CloudSyncPurchases on LegacyShopsProtocol {
  static const _fields = [
    'shopId',
    'status',
    'supplierName',
    'supplierPhone',
    'branchId',
    'items',
    'total',
    'note',
    'source',
    'orderedAt',
    'updatedAt',
    'currency',
    'currencyDecimalPlaces',
  ];

  Future<bool> pushPurchaseToCloud(int localId) async {
    try {
      final token = await _getValidToken();
      final shopId = await getLinkedShopId();
      final actor = await cachedCloudActorForIntent();
      if (token == null || shopId == null || actor == null) return false;
      // A decoded UID is only a local precondition; the server authenticates
      // the token and checks the captured actor on callable receipts.
      if (LegacyShopsProtocol.uidFromIdToken(token) != actor) {
        throw StateError('ACCOUNT_CHANGED');
      }
      var rows = await _db.db.query(
        'purchases',
        where: 'id=?',
        whereArgs: [localId],
      );
      if (rows.isEmpty) return false;
      if (rows.single['sync_status'] != 'pending') return true;
      var p = LocalPurchase.fromMap(rows.single);
      if (p.currencyCode == null ||
          p.currencyDecimalPlaces == null ||
          p.inventoryMode == null ||
          p.shopId != shopId ||
          p.actorUid != actor ||
          (p.inventoryMode == 'branch' && p.branchId == null) ||
          (p.inventoryMode == 'global' && p.branchId != null)) {
        throw StateError('PURCHASE_RECONCILIATION_REQUIRED');
      }
      // Unknown historical actor or shop bindings require review. Resolve
      // local SKU identities once without reassigning the original intent.
      await _db.db.transaction((tx) async {
        final current =
            (await tx.query(
              'purchases',
              where: 'id=?',
              whereArgs: [localId],
            )).single;
        if (jsonEncode(current) != jsonEncode(rows.single)) {
          throw StateError('SYNC_INCOMPLETE');
        }
        final mapped = <Map<String, dynamic>>[];
        for (final item in p.items) {
          var productId = item.productId;
          if (productId.isEmpty && item.localId != null) {
            final products = await tx.query(
              'products',
              columns: ['cloud_id'],
              where: 'id=?',
              whereArgs: [item.localId],
            );
            productId = products.firstOrNull?['cloud_id'] as String? ?? '';
          }
          if (productId.isEmpty) {
            throw StateError('PURCHASE_PRODUCT_MAPPING_REQUIRED');
          }
          mapped.add({...item.toLocalMap(), 'productId': productId});
        }
        await tx.update(
          'purchases',
          {'items': jsonEncode(mapped)},
          where: 'id=?',
          whereArgs: [localId],
        );
      });
      rows = await _db.db.query(
        'purchases',
        where: 'id=?',
        whereArgs: [localId],
      );
      final snapshot = rows.single;
      p = LocalPurchase.fromMap(snapshot);
      final items = [for (final it in p.items) it.toMap()];
      final draft = <String, dynamic>{
        'shopId': shopId,
        'status': p.status,
        'supplierName': p.supplierName,
        'supplierPhone': p.supplierPhone,
        'branchId': p.branchId,
        'items': items,
        'total': p.total,
        'note': p.note,
        'source': p.source,
        'currency': p.currencyCode,
        'currencyDecimalPlaces': p.currencyDecimalPlaces,
        'orderedAt': p.createdAt.toUtc().toIso8601String(),
        if (p.receivedAt != null)
          'receivedAt': p.receivedAt!.toUtc().toIso8601String(),
      };
      if (p.status == 'received') {
        final capacity = await _callFunction('getShopCapacity', {
          'shopId': shopId,
        });
        if ((capacity['supportedStockProtocols'] as List?)?.contains(
              'idempotent-purchase-receipts-v1',
            ) !=
            true) {
          throw StateError('PURCHASE_UPGRADE_REQUIRED');
        }
        final result = await _callFunction('receivePurchase', {
          'shopId': shopId,
          'purchaseId': p.cloudId,
          'items': items,
          'purchase': draft,
          'expectedActorUid': actor,
          'expectedCurrency': p.currencyCode,
          if (p.branchId != null) 'branchId': p.branchId,
        });
        final returnedItems = result['items'];
        if (result['protocol'] != 'idempotent-purchase-receipts-v1' ||
            result['receiptVersion'] != 1 ||
            result['purchaseId'] != p.cloudId ||
            result['shopId'] != shopId ||
            result['currency'] != p.currencyCode ||
            result['currencyDecimalPlaces'] != p.currencyDecimalPlaces ||
            result['branchId'] != p.branchId ||
            result['total'] != p.total ||
            returnedItems is! List ||
            returnedItems.length != items.length) {
          throw StateError('PURCHASE_RECONCILIATION_REQUIRED');
        }
        for (var i = 0; i < items.length; i++) {
          if (returnedItems[i] is! Map ||
              items[i].entries.any(
                (e) => (returnedItems[i] as Map)[e.key] != e.value,
              )) {
            throw StateError('PURCHASE_RECONCILIATION_REQUIRED');
          }
        }
      } else {
        final headers = {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $token',
        };
        final url = '${LegacyShopsProtocol._firestoreBase}/purchases/${p.cloudId}';
        final current = await _get(Uri.parse(url), headers: headers);
        String precondition;
        if (current.statusCode == 404) {
          precondition = 'currentDocument.exists=false';
        } else if (current.statusCode == 200) {
          final doc = jsonDecode(current.body) as Map;
          final fields = decodeFirestoreFields(
            doc['fields'] as Map<String, dynamic>?,
          );
          if (fields['shopId'] != shopId ||
              fields['status'] == 'received' ||
              doc['updateTime'] is! String) {
            throw StateError('PURCHASE_RECONCILIATION_REQUIRED');
          }
          precondition =
              'currentDocument.updateTime=${Uri.encodeQueryComponent(doc['updateTime'] as String)}';
        } else {
          return false;
        }
        draft.remove('receivedAt');
        final response = await _patch(
          Uri.parse('$url?${firestoreUpdateMask(_fields)}&$precondition'),
          headers: headers,
          body: jsonEncode({
            'fields': encodeFirestoreFields({
              ...draft,
              'updatedAt': DateTime.now(),
            }),
          }),
        );
        if (response.statusCode != 200) {
          throw StateError('PURCHASE_SYNC_FAILED');
        }
      }
      final acknowledged = await _ackCatalogSnapshot(
        'purchases',
        localId,
        snapshot,
      );
      if (acknowledged) {
        await _db.db.update(
          'purchases',
          {'sync_error': null},
          where: "id=? AND sync_status='synced'",
          whereArgs: [localId],
        );
      }
      return acknowledged;
    } catch (error) {
      final detail = '$error'.toUpperCase();
      await _db.db.update(
        'purchases',
        {
          'sync_error':
              detail.contains('RECONCILIATION') ||
                      detail.contains('CONFLICT') ||
                      detail.contains('ACCOUNT_CHANGED')
                  ? 'conflict'
                  : 'failed',
        },
        where: "id=? AND sync_status='pending'",
        whereArgs: [localId],
      );
      await _prefs.setString('cloud_purchase_sync_error', '$error');
      debugPrint('[CloudSync] purchase remains pending: $error');
      return false;
    }
  }

  Future<CloudSyncResult> pushAllLocalPurchases() async {
    try {
      final pending = await _db.db.rawQuery(
        "SELECT id FROM purchases WHERE sync_status = 'pending'",
      );
      var count = 0;
      for (final row in pending) {
        if (await pushPurchaseToCloud(row['id'] as int)) count++;
      }
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error:
            count == pending.length
                ? null
                : (await _prefs.getString('cloud_purchase_sync_error') ??
                    'SYNC_INCOMPLETE'),
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalPurchases: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Pulls the shop's latest purchases (orders made on the web or phone
  /// to receive here, and what was received elsewhere). Ones changed here
  /// and not pushed yet are kept as they are.
  Future<CloudSyncResult> syncPurchasesFromCloud() async {
    try {
      final token = await _getValidToken();
      if (token == null) {
        return const CloudSyncResult(success: false, error: 'Not signed in.');
      }
      final shopId = await getLinkedShopId();
      if (shopId == null) {
        return const CloudSyncResult(success: false, error: 'Not linked.');
      }
      final docs = await _runQuery({
        'from': [
          {'collectionId': 'purchases'},
        ],
        'where': LegacyShopsProtocol._whereEquals('shopId', shopId),
      }, token: token);
      var count = 0;
      for (final doc in docs) {
        final id = (doc['name'] as String).split('/').last;
        final f = decodeFirestoreFields(doc['fields'] as Map<String, dynamic>?);
        final local = await _db.db.query(
          'purchases',
          columns: ['id', 'sync_status'],
          where: 'cloud_id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (local.isNotEmpty && local.first['sync_status'] != 'synced') {
          continue;
        }
        final created =
            (f['createdAt'] as DateTime?) ??
            (f['orderedAt'] as DateTime?) ??
            DateTime.now();
        final values = <String, Object?>{
          'cloud_id': id,
          'status': f['status'] as String? ?? 'ordered',
          'supplier_name': f['supplierName'] as String? ?? '',
          'supplier_phone': f['supplierPhone'] as String? ?? '',
          'branch_id': f['branchId'] as String?,
          'items': jsonEncode([
            for (final it in (f['items'] as List? ?? const []))
              PurchaseItem.fromMap(
                Map<String, dynamic>.from(it as Map),
              ).toLocalMap(),
          ]),
          'total': (f['total'] as num?)?.toDouble() ?? 0,
          'note': f['note'] as String? ?? '',
          'source': f['source'] as String? ?? 'web',
          'created_at': created.toLocal().toIso8601String(),
          'received_at':
              (f['receivedAt'] as DateTime?)?.toLocal().toIso8601String(),
          'sync_status': 'synced',
          'currency_code': f['currency'] as String?,
          'currency_decimal_places':
              (f['currencyDecimalPlaces'] as num?)?.toInt(),
          'shop_id': shopId,
          'inventory_mode':
              f['branchId'] != null
                  ? 'branch'
                  : (await StockPerBranch.enabled() ? null : 'global'),
        };
        if (local.isEmpty) {
          await _db.db.insert('purchases', values);
        } else {
          await _db.db.update(
            'purchases',
            values,
            where: 'id = ?',
            whereArgs: [local.first['id']],
          );
        }
        count++;
      }
      return CloudSyncResult(success: true, count: count);
    } catch (e) {
      debugPrint('[CloudSync] syncPurchasesFromCloud: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }
}
