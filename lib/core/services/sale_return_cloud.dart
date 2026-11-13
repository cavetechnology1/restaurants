part of 'sale_return_service.dart';

extension LinkedSaleReturns on SaleReturnService {
  static const protocol = 'idempotent-order-returns-v1';
  String _stable(Object? value) {
    Object? sorted(Object? v) {
      if (v is Map) {
        final keys = v.keys.map((k) => k.toString()).toList()..sort();
        return {for (final k in keys) k: sorted(v[k])};
      }
      if (v is List) return v.map(sorted).toList();
      return v;
    }

    return jsonEncode(sorted(value));
  }

  Future<bool> _requiresCloud(int orderId) async =>
      await cloud.getLinkedShopId() != null ||
      (await _db.db.query(
        'orders',
        where: "id=? AND (source<>'pos' OR sync_status='synced')",
        whereArgs: [orderId],
      )).isNotEmpty;

  Future<({String shop, String actor})> _context(int? actorId) async {
    if (actorId != null) {
      await InventoryService.requireActor(_db.db, actorId, ownerOnly: true);
    }
    final shop = await cloud.getLinkedShopId(),
        actor = await cloud.cachedCloudActorForIntent();
    if (shop == null || actor == null) {
      throw StateError('RETURN_BACKEND_REQUIRED');
    }
    return (shop: shop, actor: actor);
  }

  Future<
    ({
      Map<String, Object?> order,
      List<Map<String, Object?>> items,
      List<dynamic> original,
    })
  >
  _source(int orderId) async {
    final order =
        (await _db.db.query(
          'orders',
          where: 'id=?',
          whereArgs: [orderId],
        )).single;
    final states = await _db.db.query(
      'cloud_order_state',
      where: 'order_id=?',
      whereArgs: [orderId],
    );
    if (order['cloud_id'] == null ||
        order['sync_status'] != 'synced' ||
        states.firstOrNull?['receipt_json'] == null ||
        states.firstOrNull?['conflict'] != null) {
      throw StateError('RETURN_ORIGINAL_SYNC_REQUIRED');
    }
    final snapshot = decodeFirestoreFields(
      Map<String, dynamic>.from(
        jsonDecode(states.single['receipt_json'] as String) as Map,
      ),
    );
    final original = snapshot['items'] as List? ?? [];
    final items =
        order['source'] == 'web'
            ? [
              for (var i = 0; i < original.length; i++)
                {
                  'id': -(i + 1),
                  'product_id': null,
                  'product_name': (original[i] as Map)['productName'] ?? '',
                  'qty': (original[i] as Map)['quantity'],
                  'line_total': (original[i] as Map)['total'],
                },
            ]
            : await _db.db.query(
              'order_items',
              where: 'order_id=?',
              whereArgs: [orderId],
              orderBy: 'id',
            );
    if (items.length != original.length || items.isEmpty) {
      throw StateError('RETURN_SALE_REVIEW_REQUIRED');
    }
    for (var i = 0; i < items.length; i++) {
      if (items[i]['qty'] != (original[i] as Map)['quantity'] ||
          ((items[i]['line_total'] as num).toDouble() -
                      ((original[i] as Map)['total'] as num).toDouble())
                  .abs() >
              1e-8) {
        throw StateError('RETURN_SALE_REVIEW_REQUIRED');
      }
      if (order['source'] != 'web') {
        final product = await _db.db.query(
          'products',
          where: 'id=?',
          whereArgs: [items[i]['product_id']],
        );
        if (product.firstOrNull?['cloud_id'] !=
            (original[i] as Map)['productId']) {
          throw StateError('RETURN_PRODUCT_REVIEW_REQUIRED');
        }
      }
    }
    return (order: order, items: items, original: original);
  }

  String _quoteKey(int actorId, int orderId, List<ReturnLine> lines) =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode([
                actorId,
                orderId,
                SaleReturnService._lines(lines).map((l) => l.toMap()).toList(),
              ]),
            ),
          )
          .toString();

  Map<String, Object?> _header(Map<String, dynamic> receipt, int orderId) => {
    'order_id': orderId,
    'currency_code': receipt['currency'],
    'decimal_places': receipt['currencyDecimalPlaces'],
    'amount': receipt['totalAmount'],
    'tax_amount': receipt['tax'],
    'discount_amount': receipt['discountAmount'],
    'service_charge': receipt['serviceCharge'],
    'subtotal': receipt['subtotal'],
    'delivery_fee': receipt['deliveryFee'],
  };

  Future<ReturnQuote> _cloudQuote({
    required int actorId,
    required int orderId,
    required List<ReturnLine> lines,
  }) async {
    final context = await _context(actorId), source = await _source(orderId);
    if ((await _db.db.query(
      'return_sync',
      where: "order_id=? AND canonical_id IS NULL AND status<>'cancelled'",
      whereArgs: [orderId],
      limit: 1,
    )).isNotEmpty) {
      throw StateError('RETURN_PENDING');
    }
    if (!await cloud.verifyReturnProtocol()) {
      throw StateError('RETURN_BACKEND_REQUIRED');
    }
    final selected = SaleReturnService._lines(lines);
    final requestLines = [
      for (final line in selected)
        {
          'lineIndex': source.items.indexWhere((i) => i['id'] == line.itemId),
          'quantity': line.quantity,
          'restock': line.restock,
        },
    ];
    if (requestLines.any((l) => (l['lineIndex'] as int) < 0)) {
      throw StateError('RETURN_INVALID_QUANTITY');
    }
    final result = await cloud.callReturnFunction('previewOrderReturn', {
      'shopId': context.shop,
      'orderId': source.order['cloud_id'],
      'expectedActorUid': context.actor,
      'lines': requestLines,
    });
    if (result['protocol'] != protocol ||
        result['shopId'] != context.shop ||
        result['orderId'] != source.order['cloud_id'] ||
        result['actorUid'] != context.actor ||
        result['quoteHash'] is! String) {
      throw StateError('RETURN_RECEIPT_INVALID');
    }
    final saved = {
      'request': {
        'shopId': context.shop,
        'orderId': source.order['cloud_id'],
        'expectedActorUid': context.actor,
        'lines': requestLines,
      },
      'quote': result,
    };
    await _db.db.insert('return_quotes', {
      'cache_key': _quoteKey(actorId, orderId, lines),
      'quote_json': jsonEncode(saved),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return ReturnQuote(_header(result, orderId), [
      for (final raw in result['items'] as List)
        {
          'order_item_id': source.items[(raw as Map)['lineIndex'] as int]['id'],
          'qty': raw['quantity'],
          'amount': raw['totalAmount'],
        },
    ]);
  }

  Future<Map<String, Object?>> _cloudRecord({
    required String operationId,
    required int actorId,
    required int orderId,
    required List<ReturnLine> lines,
    required String reason,
    required String method,
    required double expectedAmount,
  }) async {
    final context = await _context(actorId);
    final previous = await _db.db.query(
      'return_sync',
      where: 'id=?',
      whereArgs: [operationId],
    );
    final cached = await _db.db.query(
      'return_quotes',
      where: 'cache_key=?',
      whereArgs: [_quoteKey(actorId, orderId, lines)],
    );
    if (cached.isEmpty) throw StateError('RETURN_QUOTE_CHANGED');
    final preview = jsonDecode(cached.single['quote_json'] as String) as Map;
    final request = Map<String, dynamic>.from(preview['request'] as Map),
        quoted = Map<String, dynamic>.from(preview['quote'] as Map);
    if (request['shopId'] != context.shop ||
        request['expectedActorUid'] != context.actor ||
        (quoted['totalAmount'] as num).toDouble() != expectedAmount) {
      throw StateError('RETURN_QUOTE_CHANGED');
    }
    final payload = {
      ...request,
      'operationId': operationId,
      'reason': reason,
      'method': method,
      'expectedQuoteHash': quoted['quoteHash'],
    };
    if (previous.isNotEmpty &&
        previous.single['payload_json'] != jsonEncode(payload)) {
      throw StateError('RETURN_OPERATION_CONFLICT');
    }
    if (previous.isEmpty) {
      await _db.db.insert('return_sync', {
        'id': operationId,
        'order_id': orderId,
        'actor_id': actorId,
        'shop_id': context.shop,
        'actor_uid': context.actor,
        'payload_json': jsonEncode(payload),
        'quote_json': jsonEncode(quoted),
        'status': 'pending',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    try {
      await _deliver(operationId);
    } catch (e) {
      throw StateError('RETURN_PENDING: $e');
    }
    return (await _db.db.query(
      'sale_returns',
      where: 'id=?',
      whereArgs: [operationId],
    )).single;
  }

  Future<void> _deliver(String operationId) async {
    final row =
        (await _db.db.query(
          'return_sync',
          where: 'id=?',
          whereArgs: [operationId],
        )).single;
    if (row['canonical_id'] != null) return;
    if (row['status'] == 'cancelled') {
      throw StateError('RETURN_OPERATION_CANCELLED');
    }
    try {
      final context = await _context(null);
      if (row['shop_id'] != context.shop || row['actor_uid'] != context.actor) {
        throw StateError('RETURN_ACCOUNT_CHANGED');
      }
      final payload = Map<String, dynamic>.from(
        jsonDecode(row['payload_json'] as String) as Map,
      );
      final result = await cloud.callReturnFunction(
        'recordOrderReturn',
        payload,
      );
      final quoted = Map<String, dynamic>.from(
        jsonDecode(row['quote_json'] as String) as Map,
      );
      if (result['operationId'] != operationId ||
          result['quoteHash'] != payload['expectedQuoteHash'] ||
          result['actorUid'] != row['actor_uid'] ||
          [
            'currency',
            'currencyDecimalPlaces',
            'totalAmount',
            'tax',
            'subtotal',
            'discountAmount',
            'serviceCharge',
            'deliveryFee',
          ].any((k) => result[k] != quoted[k]) ||
          _stable(result['items']) != _stable(quoted['items'])) {
        throw StateError('RETURN_RECEIPT_INVALID');
      }
      await _acceptReceipt(
        row['order_id'] as int,
        result,
        localId: operationId,
      );
      await cloud.syncProductsFromCloud();
    } catch (e) {
      await _db.db.update(
        'return_sync',
        {
          'status':
              '$e'.contains('REVIEW') ||
                      '$e'.contains('CHANGED') ||
                      '$e'.contains('EXCEEDED') ||
                      '$e'.contains('CONFLICT')
                  ? 'conflict'
                  : 'pending',
          'error': '$e',
        },
        where: "id=? AND canonical_id IS NULL AND status<>'cancelled'",
        whereArgs: [operationId],
      );
      rethrow;
    }
  }

  /// A server tombstone serializes cancellation against in-flight delivery.
  /// An already committed credit is recovered instead; no history is removed.
  Future<void> resolvePending({
    required String operationId,
    required int actorId,
  }) async {
    final context = await _context(actorId);
    final row =
        (await _db.db.query(
          'return_sync',
          where: 'id=?',
          whereArgs: [operationId],
        )).single;
    if (row['canonical_id'] != null || row['status'] == 'cancelled') return;
    if (row['local_applied'] == 1 || row['payload_json'] == null) {
      throw StateError('RETURN_LEGACY_RECONCILIATION_REQUIRED');
    }
    if (row['shop_id'] != context.shop || row['actor_uid'] != context.actor) {
      throw StateError('RETURN_ACCOUNT_CHANGED');
    }
    final payload = Map<String, dynamic>.from(
      jsonDecode(row['payload_json'] as String) as Map,
    );
    final result = await cloud.callReturnFunction(
      'resolveOrderReturn',
      payload,
    );
    if (result['status'] != 'cancelled') {
      await _deliver(operationId);
      return;
    }
    if (result['protocol'] != protocol ||
        result['shopId'] != context.shop ||
        result['orderId'] != payload['orderId'] ||
        result['operationId'] != operationId ||
        result['actorUid'] != context.actor) {
      throw StateError('RETURN_RECEIPT_INVALID');
    }
    await _db.db.transaction((tx) async {
      await tx.update(
        'return_sync',
        {
          'status': 'cancelled',
          'error': null,
          'receipt_json': jsonEncode(result),
        },
        where: "id=? AND canonical_id IS NULL AND status<>'cancelled'",
        whereArgs: [operationId],
      );
      await tx.insert('audit_log', {
        'user_id': actorId,
        'action': 'sale_return_request_resolved',
        'detail':
            '$operationId: server confirmed cancellation before financial/stock commitment',
      });
    });
  }

  Future<void> _acceptReceipt(
    int orderId,
    Map<String, dynamic> receipt, {
    String? localId,
  }) async {
    final context = await _context(null), source = await _source(orderId);
    if (receipt['protocol'] != protocol ||
        receipt['shopId'] != context.shop ||
        receipt['orderId'] != source.order['cloud_id'] ||
        receipt['id'] is! String ||
        receipt['items'] is! List ||
        receipt['sequence'] is! int ||
        DateTime.tryParse(receipt['createdAt'] as String? ?? '') == null) {
      throw StateError('RETURN_RECEIPT_INVALID');
    }
    final own = await _db.db.query(
      'return_sync',
      where: 'id=? AND shop_id=?',
      whereArgs: [receipt['operationId'], context.shop],
    );
    final id =
        localId ??
        (own.firstOrNull?['id'] as String?) ??
        'cloud_${receipt['id']}';
    await _db.db.transaction((tx) async {
      if ((await tx.query(
        'return_sync',
        where: 'canonical_id=?',
        whereArgs: [receipt['id']],
      )).isNotEmpty) {
        return;
      }
      final existing = await tx.query(
        'sale_returns',
        where: 'id=?',
        whereArgs: [id],
      );
      final state = await tx.query(
        'return_sync',
        where: 'id=?',
        whereArgs: [id],
      );
      final actorId = state.firstOrNull?['actor_id'] as int? ?? 0;
      final header = _header(receipt, orderId);
      if (existing.isNotEmpty &&
          header.entries.any((e) => existing.single[e.key] != e.value)) {
        throw StateError('RETURN_LEGACY_RECONCILIATION_REQUIRED');
      }
      if (existing.isEmpty) {
        final actor =
            actorId == 0
                ? null
                : (await tx.query(
                  'users',
                  where: 'id=?',
                  whereArgs: [actorId],
                )).firstOrNull;
        await tx.insert('sale_returns', {
          ...header,
          'id': id,
          'fingerprint': receipt['fingerprint'],
          'actor_id': actorId,
          'actor_name': actor?['display_name'] ?? receipt['actorUid'],
          'reason': receipt['reason'],
          'method': receipt['method'],
          'created_at': receipt['createdAt'],
          'sync_status': 'synced',
        });
        for (final raw in receipt['items'] as List) {
          final line = Map<String, dynamic>.from(raw as Map),
              index = line['lineIndex'] as int;
          if (index < 0 ||
              index >= source.items.length ||
              line['productId'] !=
                  (source.original[index] as Map)['productId']) {
            throw StateError('RETURN_RECEIPT_INVALID');
          }
          final original = source.items[index];
          final products = await tx.query(
            'products',
            where: 'cloud_id=?',
            whereArgs: [line['productId']],
          );
          await tx.insert('sale_return_items', {
            'return_id': id,
            'order_item_id': original['id'],
            'product_id': products.firstOrNull?['id'] ?? original['product_id'],
            'product_name': original['product_name'],
            'qty': line['quantity'],
            'restock': line['restock'] == true ? 1 : 0,
            'amount': line['totalAmount'],
            'tax_amount': line['tax'],
            'unit_cost': line['unitCost'],
            'net_sales': (line['totalAmount'] as num) - (line['tax'] as num),
            'line_total': line['subtotal'],
          });
          final product = products.firstOrNull;
          await tx.insert('stock_movements', {
            'product_id': product?['id'] ?? 0,
            'product_name': original['product_name'],
            'sku': product?['sku'] ?? '',
            'kind': 'return_confirmed',
            'delta': 0,
            'before_qty': product?['stock_qty'],
            'after_qty': product?['stock_qty'] ?? 0,
            'reference': receipt['id'],
            'actor_id': actorId,
            'actor_name': receipt['actorUid'],
            'reason': receipt['reason'],
            'shop_id': context.shop,
            'branch_id': receipt['branchId'],
            'created_at': receipt['createdAt'],
          });
          // Stock comes from the next canonical product pull. A saved receipt's
          // stockAfter may be stale, and a previous pull may already include it.
        }
        if (source.order['customer_id'] != null) {
          await tx.rawUpdate(
            'UPDATE customers SET total_spent=MAX(0,total_spent-?) WHERE id=?',
            [receipt['totalAmount'], source.order['customer_id']],
          );
        }
      }
      final patch = {
        'status': 'synced',
        'error': null,
        'canonical_id': receipt['id'],
        'receipt_json': jsonEncode(receipt),
      };
      if (state.isEmpty) {
        await tx.insert('return_sync', {
          'id': id,
          'order_id': orderId,
          'actor_id': actorId,
          'shop_id': context.shop,
          'actor_uid': receipt['actorUid'],
          'created_at': receipt['createdAt'],
          ...patch,
        });
      } else {
        await tx.update('return_sync', patch, where: 'id=?', whereArgs: [id]);
      }
    });
    ProductService.invalidateGlobalCache();
  }

  /// Upload old local credits in historical order, without rewriting them or
  /// applying their already-recorded local stock changes a second time.
  Future<int> synchronize() async {
    if (!await cloud.verifyReturnProtocol()) {
      throw StateError('RETURN_BACKEND_REQUIRED');
    }
    final context = await _context(null);
    var count = 0;
    Object? failure;
    final foreign = await _db.db.query(
      'return_sync',
      where:
          "canonical_id IS NULL AND (shop_id<>? OR actor_uid<>?) AND status<>'cancelled'",
      whereArgs: [context.shop, context.actor],
    );
    for (final row in foreign) {
      await _db.db.update(
        'return_sync',
        {'status': 'conflict', 'error': 'RETURN_ACCOUNT_CHANGED'},
        where: 'id=?',
        whereArgs: [row['id']],
      );
      failure = StateError('RETURN_ACCOUNT_CHANGED');
    }
    final local = await _db.db.rawQuery(
      '''SELECT r.* FROM sale_returns r LEFT JOIN return_sync s ON s.id=r.id
      WHERE s.canonical_id IS NULL AND (s.id IS NULL OR s.local_applied=1) ORDER BY r.created_at,r.id''',
    );
    for (final row in local) {
      final id = row['id'] as String;
      try {
        final items = await _db.db.query(
          'sale_return_items',
          where: 'return_id=?',
          whereArgs: [id],
        );
        final lines = [
          for (final i in items)
            ReturnLine(
              i['order_item_id'] as int,
              (i['qty'] as num).toDouble(),
              restock: i['restock'] == 1,
            ),
        ];
        final saved = await _db.db.query(
          'return_sync',
          where: 'id=?',
          whereArgs: [id],
        );
        if (saved.isEmpty || saved.single['payload_json'] == null) {
          await _db.db.insert('return_sync', {
            'id': id,
            'order_id': row['order_id'],
            'actor_id': row['actor_id'],
            'shop_id': context.shop,
            'actor_uid': context.actor,
            'status': 'pending',
            'local_applied': 1,
            'created_at': row['created_at'],
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          // Original local user may be archived; owner authorization is checked
          // by the current authenticated cloud owner, not the historical actor.
          final source = await _source(row['order_id'] as int);
          final request = {
            'shopId': context.shop,
            'orderId': source.order['cloud_id'],
            'expectedActorUid': context.actor,
            'lines': [
              for (final l in lines)
                {
                  'lineIndex': source.items.indexWhere(
                    (i) => i['id'] == l.itemId,
                  ),
                  'quantity': l.quantity,
                  'restock': l.restock,
                },
            ],
          };
          final preview = await cloud.callReturnFunction(
            'previewOrderReturn',
            request,
          );
          final header = _header(preview, row['order_id'] as int);
          if (header.entries.any((e) => row[e.key] != e.value)) {
            throw StateError('RETURN_LEGACY_RECONCILIATION_REQUIRED');
          }
          await _db.db.update(
            'return_sync',
            {
              'payload_json': jsonEncode({
                ...request,
                'operationId': id,
                'reason': row['reason'],
                'method': row['method'],
                'expectedQuoteHash': preview['quoteHash'],
              }),
              'quote_json': jsonEncode(preview),
            },
            where: 'id=?',
            whereArgs: [id],
          );
        }
        await _deliver(id);
        count++;
      } catch (e) {
        failure = e;
        await _db.db.update(
          'return_sync',
          {'status': 'conflict', 'error': '$e'},
          where: "id=? AND canonical_id IS NULL AND status<>'cancelled'",
          whereArgs: [id],
        );
        // Preserve chronological cumulative entitlements for later local notes.
        break;
      }
    }
    final pending = await _db.db.query(
      'return_sync',
      where:
          "canonical_id IS NULL AND status<>'cancelled' AND payload_json IS NOT NULL AND local_applied=0 AND shop_id=? AND actor_uid=?",
      whereArgs: [context.shop, context.actor],
      orderBy: 'created_at,id',
    );
    for (final row in pending) {
      try {
        await _deliver(row['id'] as String);
        count++;
      } catch (e) {
        failure = e;
      }
    }
    // Read the canonical ledger after pushes so other tills' credits also appear.
    final orders = await _db.db.rawQuery(
      '''SELECT o.*,s.snapshot_json FROM orders o
      JOIN cloud_order_state s ON s.order_id=o.id
      WHERE o.cloud_id IS NOT NULL AND o.sync_status='synced' AND o.is_archived=0''',
    );
    for (final order in orders) {
      try {
        var cursor = 0;
        final snapshot = decodeFirestoreFields(
          Map<String, dynamic>.from(
            jsonDecode(order['snapshot_json'] as String) as Map,
          ),
        );
        final version =
            ((snapshot['returnSummary'] as Map?)?['version'] as num?)
                ?.toInt() ??
            0;
        if (version == 0) continue;
        final known = await _db.db.query(
          'return_sync',
          columns: ['receipt_json'],
          where: 'order_id=? AND canonical_id IS NOT NULL',
          whereArgs: [order['id']],
        );
        final sequences = {
          for (final row in known)
            (jsonDecode(row['receipt_json'] as String) as Map)['sequence'],
        };
        while (sequences.contains(cursor + 1)) {
          cursor++;
        }
        if (cursor >= version) continue;
        bool more;
        do {
          final result = await cloud.callReturnFunction('readOrderReturns', {
            'shopId': context.shop,
            'orderId': order['cloud_id'],
            'expectedActorUid': context.actor,
            'afterSequence': cursor,
          });
          if (result['protocol'] != protocol ||
              result['shopId'] != context.shop ||
              result['orderId'] != order['cloud_id']) {
            throw StateError('RETURN_RECEIPT_INVALID');
          }
          final receipts = result['receipts'] as List;
          for (final r in receipts) {
            final receipt = Map<String, dynamic>.from(r as Map);
            if ((receipt['sequence'] as int) != cursor + 1) {
              throw StateError('RETURN_RECEIPT_INVALID');
            }
            await _acceptReceipt(order['id'] as int, receipt);
            cursor = receipt['sequence'] as int;
          }
          more = result['hasMore'] == true;
          if (more && receipts.isEmpty) {
            throw StateError('RETURN_RECEIPT_INVALID');
          }
        } while (more);
      } catch (e) {
        failure = e;
      }
    }
    if (failure != null) throw failure;
    return count;
  }
}
