part of 'cloud_sync_service.dart';

const _closedOrderStatuses = {
  'cancelled',
  'canceled',
  'refunded',
  'voided',
  'void',
};

typedef _FirestoreRevision = ({int seconds, int nanos});

_FirestoreRevision? _revisionFromServer(dynamic value) {
  if (value is! Map || value['seconds'] is! int || value['nanos'] is! int) {
    return null;
  }
  final seconds = value['seconds'] as int, nanos = value['nanos'] as int;
  if (seconds < 0 || nanos < 0 || nanos > 999999999) return null;
  return (seconds: seconds, nanos: nanos);
}

_FirestoreRevision? _revisionFromDocument(dynamic value) {
  if (value is! String) return null;
  final match = RegExp(
    r'^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,9}))?Z$',
  ).firstMatch(value);
  if (match == null) return null;
  final base = CloudSyncService.parseRecordedUtc('${match[1]}Z');
  if (base == null || base.millisecondsSinceEpoch < 0) return null;
  return (
    seconds: base.millisecondsSinceEpoch ~/ 1000,
    nanos: int.parse((match[2] ?? '').padRight(9, '0')),
  );
}

int _compareRevision(_FirestoreRevision a, _FirestoreRevision b) =>
    a.seconds != b.seconds
        ? a.seconds.compareTo(b.seconds)
        : a.nanos.compareTo(b.nanos);

/// The same SQLite transaction must capture and compare every local input.
Future<String> _wireOrderSnapshot(DatabaseExecutor tx, int id) async {
  final orders = await tx.query('orders', where: 'id=?', whereArgs: [id]);
  if (orders.length != 1) throw StateError('ORDER_RECONCILIATION_REQUIRED');
  final items = await tx.query(
    'order_items',
    where: 'order_id=?',
    whereArgs: [id],
    orderBy: 'id',
  );
  final tenders = await tx.query(
    'order_tenders',
    where: 'order_id=?',
    whereArgs: [id],
    orderBy: 'id',
  );
  final payments = await tx.query(
    'due_payments',
    where: 'order_id=?',
    whereArgs: [id],
    orderBy: 'id',
  );
  final paymentJournals = <Map<String, Object?>>[];
  for (final payment in payments) {
    paymentJournals.addAll(
      await tx.query(
        'exact_wire_intents',
        where: 'kind=? AND local_id=?',
        whereArgs: ['order-payment', payment['id']],
      ),
    );
  }
  return jsonEncode({
    'order': orders.single,
    'items': items,
    'tenders': tenders,
    'payments': payments,
    'paymentJournals': paymentJournals,
  });
}

/// Dependencies used to build the first request, checked before it is frozen.
/// Once frozen, unrelated catalog/customer changes must not strand a retry.
Future<String> _wireOrderResolutionSnapshot(DatabaseExecutor tx, int id) async {
  final orders = await tx.query('orders', where: 'id=?', whereArgs: [id]);
  if (orders.length != 1) throw StateError('ORDER_RECONCILIATION_REQUIRED');
  final items = await tx.query(
    'order_items',
    columns: ['product_id'],
    where: 'order_id=?',
    whereArgs: [id],
  );
  final products = <Map<String, Object?>>[];
  for (final productId
      in items.map((i) => i['product_id']).toSet().toList()
        ..sort((a, b) => (a as int).compareTo(b as int))) {
    products.addAll(
      await tx.query(
        'products',
        columns: ['id', 'cloud_id', 'sync_status'],
        where: 'id=?',
        whereArgs: [productId],
      ),
    );
  }
  final customerId = orders.single['customer_id'];
  final customer =
      customerId == null
          ? []
          : await tx.query(
            'customers',
            columns: ['id', 'name', 'phone', 'cloud_id', 'sync_status'],
            where: 'id=?',
            whereArgs: [customerId],
          );
  final shop = await tx.query(
    'shop_profile',
    columns: ['id', 'base_currency', 'track_stock'],
    where: 'id=1',
  );
  final currencies = await tx.query(
    'currencies',
    columns: ['code', 'decimal_places'],
    where: 'code=?',
    whereArgs: [orders.single['currency_code']],
  );
  return jsonEncode({
    'products': products,
    'customer': customer,
    'shop': shop,
    'currencies': currencies,
    'stockPerBranch': await tx.query(
      'app_settings',
      columns: ['key', 'value'],
      where: 'key=?',
      whereArgs: ['stock_per_branch'],
    ),
  });
}

/// An order receipt may cover due payments included in that exact request only
/// when each was created locally with a bound, never-separately-sent journal.
Future<List<int>> _eligibleEmbeddedPayments(
  DatabaseExecutor tx,
  int orderId,
  String actor,
  String shopId,
) async {
  final payments = await tx.query(
    'due_payments',
    where: 'order_id=?',
    whereArgs: [orderId],
    orderBy: 'id',
  );
  final ids = <int>[];
  final cloudIds = <String>{};
  for (final payment in payments) {
    final id = payment['id'] as int, cloudId = payment['cloud_payment_id'];
    final journal = await tx.query(
      'exact_wire_intents',
      where: 'kind=? AND local_id=?',
      whereArgs: ['order-payment', id],
    );
    if (payment['sync_status'] != 'pending' ||
        payment['cloud_actor_uid'] != actor ||
        payment['cloud_shop_id'] != shopId ||
        cloudId is! String ||
        cloudId.isEmpty ||
        !cloudIds.add(cloudId) ||
        journal.length != 1 ||
        journal.single['actor_uid'] != actor ||
        journal.single['shop_id'] != shopId ||
        journal.single['payload'] != null ||
        journal.single['snapshot'] != null ||
        journal.single['fingerprint'] != null) {
      throw StateError('ORDER_RECONCILIATION_REQUIRED');
    }
    ids.add(id);
  }
  return ids;
}

Future<String> _wirePaymentSnapshot(DatabaseExecutor tx, int paymentId) async {
  final payments = await tx.query(
    'due_payments',
    where: 'id=?',
    whereArgs: [paymentId],
  );
  if (payments.length != 1) throw StateError('ORDER_RECONCILIATION_REQUIRED');
  final orders = await tx.query(
    'orders',
    columns: [
      'id',
      'cloud_id',
      'cloud_shop_id',
      'currency_code',
      'currency_decimal_places',
    ],
    where: 'id=?',
    whereArgs: [payments.single['order_id']],
  );
  if (orders.length != 1) throw StateError('ORDER_RECONCILIATION_REQUIRED');
  return jsonEncode({'payment': payments.single, 'order': orders.single});
}

/// Earlier versions stored entire mutable catalog/order rows in the journal.
/// Compare only the audited immutable operation projection; never rewrite or
/// infer identity, and reject unknown snapshot shapes.
bool _compatibleWireSnapshots(String kind, String saved, String current) {
  try {
    dynamic projection(String source) {
      final v = jsonDecode(source);
      if (v is! Map) throw StateError('invalid');
      if (kind == 'order-create') {
        if (v.keys.any(
              (k) =>
                  !{
                    'order',
                    'items',
                    'tenders',
                    'payments',
                    'paymentJournals',
                    'products',
                    'customer',
                    'shop',
                    'currencies',
                  }.contains(k),
            ) ||
            v['order'] is! Map ||
            v['items'] is! List ||
            v['tenders'] is! List ||
            v['payments'] is! List ||
            (!v.containsKey('paymentJournals') &&
                (v['payments'] as List).isNotEmpty) ||
            (v.containsKey('paymentJournals') &&
                v['paymentJournals'] is! List)) {
          throw StateError('invalid');
        }
        return {
          'order': v['order'],
          'items': v['items'],
          'tenders': v['tenders'],
          'payments': v['payments'],
          'paymentJournals': v['paymentJournals'] ?? [],
        };
      }
      if (kind != 'order-payment' ||
          v.keys.any((k) => !{'order', 'payment'}.contains(k)) ||
          v['order'] is! Map ||
          v['payment'] is! Map) {
        throw StateError('invalid');
      }
      final order = v['order'] as Map;
      const fields = [
        'id',
        'cloud_id',
        'cloud_shop_id',
        'currency_code',
        'currency_decimal_places',
      ];
      if (fields.any((key) => !order.containsKey(key))) {
        throw StateError('invalid');
      }
      return {
        'payment': v['payment'],
        'order': {for (final key in fields) key: order[key]},
      };
    }

    return jsonEncode(projection(saved)) == jsonEncode(projection(current));
  } catch (_) {
    return false;
  }
}

/// Narrow recovery for a sale frozen with no later due-payment rows: accept
/// only subsequently appended, still-unsent bound dues and the exact local
/// balance changes they explain. All original sale inputs must stay equal.
bool _onlyAppendedUnsentDues(String saved, String current) {
  try {
    final before = jsonDecode(saved), after = jsonDecode(current);
    if (before is! Map ||
        after is! Map ||
        before['order'] is! Map ||
        after['order'] is! Map ||
        before['items'] is! List ||
        before['tenders'] is! List ||
        before['payments'] is! List ||
        after['payments'] is! List ||
        (before['payments'] as List).isNotEmpty ||
        (before['paymentJournals'] != null &&
            before['paymentJournals'] is! List) ||
        ((before['paymentJournals'] as List?) ?? []).isNotEmpty ||
        after['paymentJournals'] is! List ||
        (after['payments'] as List).isEmpty ||
        jsonEncode(before['items']) != jsonEncode(after['items']) ||
        jsonEncode(before['tenders']) != jsonEncode(after['tenders'])) {
      return false;
    }
    const allowedKeys = {
      'order',
      'items',
      'tenders',
      'payments',
      'paymentJournals',
      'products',
      'customer',
      'shop',
      'currencies',
    };
    if (before.keys.any((key) => !allowedKeys.contains(key)) ||
        after.keys.any((key) => !allowedKeys.contains(key))) {
      return false;
    }
    final old = Map<String, dynamic>.from(before['order'] as Map),
        now = Map<String, dynamic>.from(after['order'] as Map);
    final oldPaid = old.remove('paid_amount'),
        oldDue = old.remove('due_amount'),
        oldStatus = old.remove('status');
    final nowPaid = now.remove('paid_amount'),
        nowDue = now.remove('due_amount'),
        nowStatus = now.remove('status');
    if (jsonEncode(old) != jsonEncode(now) ||
        old['sync_status'] != 'pending' ||
        oldStatus != 'due' ||
        oldPaid is! num ||
        oldDue is! num ||
        nowPaid is! num ||
        nowDue is! num ||
        old['total_amount'] is! num ||
        old['currency_decimal_places'] is! int ||
        (old['currency_decimal_places'] as int) < 0 ||
        (old['currency_decimal_places'] as int) > 4) {
      return false;
    }
    final precision = MoneyPrecision(old['currency_decimal_places'] as int);
    int units(num value) {
      final d = value.toDouble();
      if (!d.isFinite || precision.round(d) != d) throw StateError('invalid');
      return precision.units(d);
    }

    final total = units(old['total_amount'] as num),
        priorPaid = units(oldPaid),
        priorDue = units(oldDue);
    if (priorPaid < 0 || priorDue <= 0 || priorPaid + priorDue != total) {
      return false;
    }
    var added = 0;
    for (final value in after['payments'] as List) {
      if (value is! Map || value['amount'] is! num) return false;
      final amount = units(value['amount'] as num);
      if (amount <= 0) return false;
      added += amount;
    }
    final remaining = priorDue - added;
    return remaining >= 0 &&
        units(nowPaid) == priorPaid + added &&
        units(nowDue) == remaining &&
        nowStatus == (remaining == 0 ? 'completed' : 'due');
  } catch (_) {
    return false;
  }
}

Future<({FrozenWireIntent intent, List<int> includedPaymentIds})>
_loadFrozenOrderForCurrent(
  DatabaseExecutor tx, {
  required int orderId,
  required String actor,
  required String shop,
  required String currentSnapshot,
}) async {
  final rows = await tx.query(
    'exact_wire_intents',
    columns: ['snapshot'],
    where: 'kind=? AND local_id=?',
    whereArgs: ['order-create', orderId],
  );
  final saved = rows.firstOrNull?['snapshot'];
  if (rows.length != 1 || saved is! String) {
    throw StateError('ORDER_RECONCILIATION_REQUIRED');
  }
  final exact = _compatibleWireSnapshots(
    'order-create',
    saved,
    currentSnapshot,
  );
  if (!exact && !_onlyAppendedUnsentDues(saved, currentSnapshot)) {
    throw StateError('ORDER_RECONCILIATION_REQUIRED');
  }
  final eligible = await _eligibleEmbeddedPayments(tx, orderId, actor, shop);
  final intent = await ExactWireIntentStore.loadFrozen(
    tx,
    kind: 'order-create',
    localId: orderId,
    actor: actor,
    shop: shop,
    snapshot: saved,
  );
  return (intent: intent, includedPaymentIds: exact ? eligible : <int>[]);
}

Future<FrozenWireIntent> _loadCompatibleFrozen(
  DatabaseExecutor tx, {
  required String kind,
  required int localId,
  required String actor,
  required String shop,
  required String currentSnapshot,
}) async {
  final rows = await tx.query(
    'exact_wire_intents',
    columns: ['snapshot'],
    where: 'kind=? AND local_id=?',
    whereArgs: [kind, localId],
  );
  final saved = rows.firstOrNull?['snapshot'];
  if (rows.length != 1 ||
      saved is! String ||
      !_compatibleWireSnapshots(kind, saved, currentSnapshot)) {
    throw StateError('ORDER_RECONCILIATION_REQUIRED');
  }
  return ExactWireIntentStore.loadFrozen(
    tx,
    kind: kind,
    localId: localId,
    actor: actor,
    shop: shop,
    snapshot: saved,
  );
}

Future<String> _wireSessionSnapshot(DatabaseExecutor tx) async => jsonEncode(
  await tx.query(
    'app_settings',
    where: 'key IN (?,?,?,?)',
    whereArgs: [
      SecretStore.credentialRevisionKey,
      SecretStore.sessionDisabledKey,
      SecretStore.activeSessionKey,
      'cloud_sync_shop_id',
    ],
    orderBy: 'key',
  ),
);

String _cloudStatus(String status, double paid, double due) =>
    _closedOrderStatuses.contains(status)
        ? (status == 'canceled'
            ? 'cancelled'
            : status == 'void'
            ? 'voided'
            : status)
        : due > 0
        ? 'due'
        : 'completed';

Future<String> _persistPaymentIdentity(
  DatabaseExecutor tx,
  Map<String, Object?> payment,
  String installation,
) async {
  final saved = payment['cloud_payment_id'] as String?;
  if (saved != null && saved.isNotEmpty) return saved;
  final id =
      CloudSyncService.duePaymentRequest(
            orderDocId: '',
            installationId: installation,
            localPaymentId: payment['id'] as int,
            amount: (payment['amount'] as num).toDouble(),
            method: payment['method'] as String,
            userId: payment['user_id'] as int,
          )['paymentId']
          as String;
  await tx.update(
    'due_payments',
    {'cloud_payment_id': id},
    where: "id=? AND (cloud_payment_id IS NULL OR cloud_payment_id='')",
    whereArgs: [payment['id']],
  );
  return id;
}

extension CloudOrderReconciliation on CloudSyncService {
  Future<void> _savePaymentConflict(
    int orderId,
    String cloudId,
    Map<String, dynamic> fields, {
    String reason = 'ORDER_PAYMENT_CONFLICT',
    bool requireManualReview = false,
  }) async {
    await _db.db.transaction((tx) async {
      final existing = await tx.query(
        'cloud_order_state',
        where: 'cloud_id=?',
        whereArgs: [cloudId],
      );
      if (requireManualReview) {
        // The rejection does not carry an authoritative document revision.
        // No pull, including one started earlier, may clear this unknown floor.
        await tx.insert('cloud_order_refresh_versions', {
          'cloud_id': cloudId,
          'seconds': null,
          'nanos': null,
          'must_refresh': 1,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await tx.insert('cloud_order_state', {
        'cloud_id': cloudId,
        'order_id': orderId,
        'snapshot_json': jsonEncode(fields),
        'conflict': reason,
        'remote_updated_at': fields['updatedAt']?['timestampValue'],
        'receipt_json':
            existing.firstOrNull?['receipt_json'] ?? jsonEncode(fields),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  /// A network acknowledgement belongs only to the exact uploaded snapshot.
  /// Identity mapping survives a concurrent edit; its dirty marker must too.
  Future<bool> _ackCatalogSnapshot(
    String table,
    Object id,
    Map<String, Object?> snapshot, {
    String key = 'id',
  }) => _db.db.transaction((tx) async {
    final current = await tx.query(table, where: '$key=?', whereArgs: [id]);
    if (current.isEmpty) return false;
    final matches = snapshot.entries.every(
      (e) => e.key == 'cloud_id' || current.single[e.key] == e.value,
    );
    if (!matches) return false;
    await tx.update(
      table,
      {'sync_status': 'synced'},
      where: '$key=?',
      whereArgs: [id],
    );
    return true;
  });

  /// A cloud ID identifies one sale across tills. Receipt labels, local row IDs
  /// and local cashier IDs are never used to merge two different sales.
  Future<bool> _reconcileCloudOrder(
    String cloudId,
    Map<String, dynamic> fields,
    String shopId,
    String installation,
    String? expectedActor,
    String? documentUpdateTime,
  ) async {
    // Projection acknowledgements never belong to the economic /orders feed.
    // Fail closed even for an unknown projection version; never reinterpret a
    // misrouted receipt as a sale or overwrite a pending local order with it.
    final protocol = _getString(fields['protocol']);
    if (isNonEconomicOrderProjection(
      protocol: protocol,
      hasEconomicOwner: fields.containsKey('economicOwner'),
      hasBookkeepingAction: fields.containsKey('bookkeepingAction'),
    )) {
      return false;
    }
    if (_getString(fields['shopId']) != shopId) {
      throw StateError('ORDER_RECONCILIATION_REQUIRED');
    }
    return _db.db.transaction((tx) async {
      final versions = await tx.query(
        'cloud_order_refresh_versions',
        where: 'cloud_id=?',
        whereArgs: [cloudId],
      );
      final fence = versions.firstOrNull;
      final incomingRevision = _revisionFromDocument(documentUpdateTime);
      if (fence != null) {
        final required = _revisionFromServer({
          'seconds': fence['seconds'],
          'nanos': fence['nanos'],
        });
        if (required == null ||
            incomingRevision == null ||
            _compareRevision(incomingRevision, required) < 0) {
          return false;
        }
      }
      var existing = await tx.query(
        'orders',
        where: 'cloud_id=?',
        whereArgs: [cloudId],
      );
      if (existing.isEmpty) {
        // Bind only an exact historical cloud ID derivation. Never adopt by
        // receipt number, customer email or a coincident local numeric ID.
        final legacy = await tx.query(
          'orders',
          where: "cloud_id IS NULL AND source='pos'",
        );
        final matches =
            legacy
                .where(
                  (r) =>
                      ReviewLink.cloudOrderId(
                        r['id'] as int,
                        r['created_at'] as String,
                      ) ==
                      cloudId,
                )
                .toList();
        if (matches.length == 1) {
          await tx.update(
            'orders',
            {'cloud_id': cloudId},
            where: 'id=?',
            whereArgs: [matches.single['id']],
          );
          existing = [
            {...matches.single, 'cloud_id': cloudId},
          ];
        }
      }
      final oldState = await tx.query(
        'cloud_order_state',
        where: 'cloud_id=?',
        whereArgs: [cloudId],
      );
      if (oldState.firstOrNull?['conflict'] ==
          'ORDER_DELETED_RECONCILIATION_REQUIRED') {
        return false;
      }
      final updated =
          _getString(fields['updatedAt']) ??
          fields['updatedAt']?['timestampValue'] as String?;
      final previousDate = DateTime.tryParse(
        oldState.firstOrNull?['remote_updated_at'] as String? ?? '',
      );
      final incomingDate = DateTime.tryParse(updated ?? '');
      // A fenced order is ordered by Firestore's document revision, not by
      // the editable application timestamp, which may move backwards.
      if (fence == null &&
          previousDate != null &&
          incomingDate != null &&
          incomingDate.isBefore(previousDate)) {
        return true;
      }

      final total = _fDouble(fields['totalAmount']);
      final paid = _fDouble(fields['paidAmount']);
      final due = _fDouble(fields['dueAmount']);
      final currency = _getString(fields['currency']) ?? 'USD';
      final places = _getInt(fields['currencyDecimalPlaces']);
      final precision = MoneyPrecision(
        places ?? currencyPreset(currency)?.decimalPlaces ?? 2,
      );
      final fulfillment = _getString(fields['fulfillmentStatus']);
      final hasReturns =
          (_getInt(
                fields['returnSummary']?['mapValue']?['fields']?['version'],
              ) ??
              0) >
          0;
      final status =
          !hasReturns && ['cancelled', 'canceled'].contains(fulfillment)
              ? 'cancelled'
              : _cloudStatus(
                _getString(fields['status']) ?? 'unpaid',
                paid,
                due,
              );
      final rawStatus = _getString(fields['status']) ?? 'unpaid';
      final source = _getString(fields['source']) ?? 'web';
      final snapshot = jsonEncode(fields);
      Future<bool> saveState(int? id, String? conflict) async {
        await tx.insert('cloud_order_state', {
          'cloud_id': cloudId,
          'order_id': id,
          'snapshot_json': snapshot,
          'receipt_json':
              oldState.firstOrNull?['receipt_json'] ??
              (id == null ? null : snapshot),
          'remote_updated_at': updated,
          'conflict': conflict,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        if (fence != null && incomingRevision != null) {
          await tx.update(
            'cloud_order_refresh_versions',
            {
              'seconds': incomingRevision.seconds,
              'nanos': incomingRevision.nanos,
              'must_refresh': conflict == null ? 0 : 1,
            },
            where: 'cloud_id=?',
            whereArgs: [cloudId],
          );
        }
        return conflict == null;
      }

      if (existing.length > 1 ||
          (!{
            'unpaid',
            'partially_paid',
            'paid',
            'due',
            'completed',
            ..._closedOrderStatuses,
          }.contains(rawStatus)) ||
          ({'paid', 'completed'}.contains(rawStatus) &&
              precision.units(due) > 0) ||
          [total, paid, due].any((n) => !n.isFinite || n < 0) ||
          (places != null && (places < 0 || places > 4)) ||
          precision.units(due) !=
              (precision.units(total) - precision.units(paid)).clamp(
                0,
                9007199254740991,
              )) {
        return saveState(
          existing.firstOrNull?['id'] as int?,
          'ORDER_RECONCILIATION_REQUIRED',
        );
      }

      int localId;
      if (existing.isEmpty) {
        final saleDate =
            fields['saleDate']?['timestampValue'] as String? ??
            fields['createdAt']?['timestampValue'] as String? ??
            DateTime.now().toUtc().toIso8601String();
        final customerCloudId = _getString(fields['customerId']);
        final customer =
            customerCloudId == null
                ? <Map<String, Object?>>[]
                : await tx.query(
                  'customers',
                  where: 'cloud_id=?',
                  whereArgs: [customerCloudId],
                );
        localId = await tx.insert('orders', {
          'receipt_number': 'CLOUD-$cloudId',
          'remote_receipt_number': _getString(fields['invoiceId']) ?? cloudId,
          'customer_id': customer.firstOrNull?['id'],
          'customer_name': _getString(fields['customerName']),
          'customer_phone': _getString(fields['customerPhone']),
          'user_id': 1,
          'subtotal': _fDouble(fields['subtotal']),
          'discount_amount': _fDouble(fields['discountAmount']),
          'tax_amount': _fDouble(fields['tax']),
          'total_amount': total,
          'paid_amount': paid,
          'due_amount': due,
          'currency_code': currency,
          'currency_decimal_places': places,
          'exchange_rate': _fDouble(fields['exchangeRate'], fallback: 1),
          'payment_method': _getString(fields['paymentMethod']) ?? 'cash',
          'status': status,
          'notes': _getString(fields['notes']),
          'sync_status': 'synced',
          'cloud_id': cloudId,
          'source': 'web',
          'origin': source,
          'stock_applied': 0,
          'branch_id': _getString(fields['branchId']),
          'branch_name': _getString(fields['branchName']),
          'created_at': saleDate,
          'updated_at': updated,
          'table_number': _getString(fields['tableNumber']),
          'service_charge': _fDouble(fields['serviceCharge']),
          'delivery_fee': _fDouble(fields['deliveryFee']),
          'service_charge_percent': _fDouble(fields['serviceChargePercent']),
          'fulfillment_status': _getString(fields['fulfillmentStatus']),
          'order_type': _getString(fields['orderType']),
          'review_token': _getString(fields['reviewToken']),
        });
        // Imported historical lines live in the immutable receipt snapshot.
        // No fake product IDs or catalog rows are created for retired products.
        final tenders =
            fields['tenderBreakdown']?['arrayValue']?['values'] as List? ?? [];
        for (final tender in tenders) {
          final f =
              (tender as Map)['mapValue']['fields'] as Map<String, dynamic>;
          await tx.insert('order_tenders', {
            'order_id': localId,
            'kind': _getString(f['kind']) ?? 'cash',
            'currency_code': _getString(f['currency']) ?? currency,
            'amount': _fDouble(f['amount']),
            'amount_in_base': _fDouble(f['amountInBase']),
          });
        }
      } else {
        final local = existing.single;
        localId = local['id'] as int;
        // A cloud ID alone cannot acknowledge a pending local sale.
        if (local['sync_status'] == 'pending') {
          return saveState(localId, 'ORDER_RECONCILIATION_REQUIRED');
        }
        if (local['currency_code'] != currency ||
            (places != null &&
                local['currency_decimal_places'] != null &&
                places != local['currency_decimal_places']) ||
            precision.units((local['total_amount'] as num).toDouble()) !=
                precision.units(total)) {
          return saveState(localId, 'ORDER_RECONCILIATION_REQUIRED');
        }
      }

      final remotePayments = <String, Map<String, dynamic>>{};
      final paymentValues =
          fields['payments']?['arrayValue']?['values'] as List? ?? [];
      for (final value in paymentValues) {
        final f = (value as Map)['mapValue']['fields'] as Map<String, dynamic>;
        final id = _getString(f['id']);
        if (id == null || remotePayments.containsKey(id)) {
          return saveState(localId, 'ORDER_PAYMENT_CONFLICT');
        }
        remotePayments[id] = f;
      }
      final pending = await tx.query(
        'due_payments',
        where: "order_id=? AND sync_status='pending'",
        whereArgs: [localId],
      );
      var pendingUnits = 0;
      for (final payment in pending) {
        if (expectedActor == null ||
            !CloudSyncService._orderIntentBoundTo(
              payment,
              expectedActor,
              shopId,
            )) {
          return saveState(localId, 'ORDER_ACTOR_RECONCILIATION_REQUIRED');
        }
        final journal = await tx.query(
          'exact_wire_intents',
          where: 'kind=? AND local_id=?',
          whereArgs: ['order-payment', payment['id']],
        );
        if (journal.length != 1) {
          return saveState(localId, 'ORDER_RECONCILIATION_REQUIRED');
        }
        final id = await _persistPaymentIdentity(tx, payment, installation);
        final remote = remotePayments[id];
        if (remote == null) {
          pendingUnits += precision.units(
            (payment['amount'] as num).toDouble(),
          );
        } else {
          final method =
              CloudSyncService.duePaymentRequest(
                orderDocId: cloudId,
                installationId: installation,
                localPaymentId: payment['id'] as int,
                amount: (payment['amount'] as num).toDouble(),
                method: payment['method'] as String,
                userId: payment['user_id'] as int,
              )['method'];
          if (precision.units(_fDouble(remote['amount'])) !=
                  precision.units((payment['amount'] as num).toDouble()) ||
              _getString(remote['method']) != method ||
              _getString(remote['recordedBy']) != expectedActor) {
            return saveState(localId, 'ORDER_PAYMENT_CONFLICT');
          }
          // The callable receipt, not a partial payment-field comparison,
          // is the only acknowledgement of a local pending payment.
          return saveState(localId, 'ORDER_RECONCILIATION_REQUIRED');
        }
      }
      if (pendingUnits > 0 &&
          (_closedOrderStatuses.contains(status) ||
              precision.units(paid) + pendingUnits > precision.units(total))) {
        if (_closedOrderStatuses.contains(status)) {
          await tx.update(
            'orders',
            {
              'status': status,
              'fulfillment_status': _getString(fields['fulfillmentStatus']),
            },
            where: 'id=?',
            whereArgs: [localId],
          );
        }
        return saveState(localId, 'ORDER_PAYMENT_CONFLICT');
      }
      final shop =
          (await tx.query(
            'shop_profile',
            columns: ['base_currency'],
            where: 'id=1',
          )).firstOrNull;
      if (pendingUnits > 0 &&
          (shop?['base_currency'] != currency ||
              oldState.firstOrNull?['conflict'] ==
                  'CURRENCY_RECONCILIATION_REQUIRED')) {
        return saveState(localId, 'CURRENCY_RECONCILIATION_REQUIRED');
      }
      if (existing.isNotEmpty &&
          _closedOrderStatuses.contains(existing.single['status']) &&
          !_closedOrderStatuses.contains(status)) {
        return saveState(localId, 'ORDER_RECONCILIATION_REQUIRED');
      }
      final localPaid = precision.units(paid) + pendingUnits;
      final localDue = (precision.units(total) - localPaid).clamp(
        0,
        9007199254740991,
      );
      await tx.update(
        'orders',
        {
          'sync_status': 'synced',
          'paid_amount': precision.value(localPaid),
          'due_amount': precision.value(localDue),
          'status':
              _closedOrderStatuses.contains(status)
                  ? status
                  : localDue > 0
                  ? 'due'
                  : 'completed',
          'updated_at': updated,
          'fulfillment_status': _getString(fields['fulfillmentStatus']),
        },
        where: 'id=?',
        whereArgs: [localId],
      );
      return saveState(localId, null);
    });
  }
}
