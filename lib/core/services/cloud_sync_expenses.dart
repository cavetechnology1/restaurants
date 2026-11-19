part of 'legacy_shops_protocol.dart';

/// Expenses between this computer and the cloud `expenses` collection.
/// Added, edited and deleted here first (ExpenseService), then pushed; the
/// ones added on the web or phone are pulled down.
extension CloudSyncExpenses on LegacyShopsProtocol {
  static const _fields = [
    'shopId',
    'date',
    'category',
    'amount',
    'note',
    'branchId',
    'recurring',
    'recurringOf',
    'lastCopiedMonth',
    'source',
    'updatedAt',
  ];

  /// Pushes one pending (or deleted) expense. True when the cloud has it.
  Future<bool> pushExpenseToCloud(int localId) async {
    try {
      final token = await _getValidToken();
      if (token == null) return false;
      final shopId = await getLinkedShopId();
      if (shopId == null) return false;
      final rows = await _db.db.query(
        'expenses',
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final e = LocalExpense.fromMap(rows.first);
      final url = '${LegacyShopsProtocol._firestoreBase}/expenses/${e.cloudId}';
      final headers = {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      };

      if (e.syncStatus == 'deleted') {
        final res = await _delete(Uri.parse(url), headers: headers);
        if (res.statusCode != 200 && res.statusCode != 404) return false;
        await _db.db.delete('expenses', where: 'id = ?', whereArgs: [localId]);
        return true;
      }

      final fields = encodeFirestoreFields({
        'shopId': shopId,
        'date': e.date,
        'category': e.category,
        'amount': e.amount,
        'note': e.note,
        'branchId': e.branchId,
        'recurring': e.recurring,
        'recurringOf': e.recurringOf,
        'lastCopiedMonth': e.lastCopiedMonth,
        'source': 'desktop',
        'updatedAt': DateTime.now(),
      });
      // Creates it if missing; leaves fields set elsewhere (createdBy...).
      final res = await _patch(
        Uri.parse('$url?${firestoreUpdateMask(_fields)}'),
        headers: headers,
        body: jsonEncode({'fields': fields}),
      );
      if (res.statusCode != 200) return false;
      await _db.db.update(
        'expenses',
        {'sync_status': 'synced'},
        where: "id = ? AND sync_status = 'pending'",
        whereArgs: [localId],
      );
      return true;
    } catch (e) {
      debugPrint('[CloudSync] pushExpenseToCloud: error $e');
      return false;
    }
  }

  Future<CloudSyncResult> pushAllLocalExpenseEdits() async {
    try {
      final pending = await _db.db.rawQuery(
        "SELECT id FROM expenses WHERE sync_status IN ('pending', 'deleted')",
      );
      var count = 0;
      for (final row in pending) {
        if (await pushExpenseToCloud(row['id'] as int)) count++;
      }
      return CloudSyncResult(
        success: count == pending.length,
        count: count,
        error: count == pending.length ? null : 'SYNC_INCOMPLETE',
      );
    } catch (e) {
      debugPrint('[CloudSync] pushAllLocalExpenseEdits: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  /// Pulls the shop's expenses: adds and updates the ones not waiting to
  /// be pushed from here, and removes the ones deleted online.
  Future<CloudSyncResult> syncExpensesFromCloud() async {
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
          {'collectionId': 'expenses'},
        ],
        'where': LegacyShopsProtocol._whereEquals('shopId', shopId),
      }, token: token);

      final local = {
        for (final r in await _db.db.query('expenses'))
          r['cloud_id'] as String: LocalExpense.fromMap(r),
      };
      final seen = <String>{};
      var count = 0;
      for (final doc in docs) {
        final id = (doc['name'] as String).split('/').last;
        seen.add(id);
        final f = decodeFirestoreFields(doc['fields'] as Map<String, dynamic>?);
        final date = f['date'] as DateTime?;
        if (date == null) continue;
        final mine = local[id];
        // Edited or deleted here and not pushed yet: this computer wins.
        if (mine != null && mine.syncStatus != 'synced') continue;
        final cloudMonth = f['lastCopiedMonth'] as String?;
        final values = <String, Object?>{
          'cloud_id': id,
          'date': date.toLocal().toIso8601String(),
          'category': f['category'] as String? ?? 'other',
          'amount': (f['amount'] as num?)?.toDouble() ?? 0,
          'note': f['note'] as String? ?? '',
          'branch_id': f['branchId'] as String?,
          'recurring': f['recurring'] == true ? 1 : 0,
          'recurring_of': f['recurringOf'] as String?,
          'last_copied_month': _laterMonth(cloudMonth, mine?.lastCopiedMonth),
          'sync_status': 'synced',
        };
        if (mine == null) {
          await _db.db.insert('expenses', values);
        } else {
          await _db.db.update(
            'expenses',
            values,
            where: 'id = ?',
            whereArgs: [mine.id],
          );
        }
        count++;
      }
      // Deleted online (and not changed here since).
      for (final e in local.values) {
        if (e.syncStatus == 'synced' && !seen.contains(e.cloudId)) {
          await _db.db.delete('expenses', where: 'id = ?', whereArgs: [e.id]);
        }
      }
      return CloudSyncResult(success: true, count: count);
    } catch (e) {
      debugPrint('[CloudSync] syncExpensesFromCloud: error $e');
      return CloudSyncResult(success: false, error: e.toString());
    }
  }

  static String? _laterMonth(String? a, String? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.compareTo(b) >= 0 ? a : b;
  }
}
