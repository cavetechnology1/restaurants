part of 'legacy_shops_protocol.dart';

/// An open order still to print in the kitchen.
class KitchenOrderToPrint {
  const KitchenOrderToPrint({
    required this.id,
    required this.updateTime,
    required this.createdAt,
    required this.items,
    this.table,
    this.orderType,
    this.customerName,
    this.note,
  });
  final String id;

  /// The document's version, so only one computer can claim it.
  final String updateTime;
  final DateTime createdAt;
  final List<
    ({String productId, String name, String nameAr, double qty, String? note})
  >
  items;
  final String? table;
  final String? orderType;
  final String? customerName;
  final String? note;
}

/// An open order placed online (shop page, table QR code, a waiter's
/// phone): what the Orders screen's Online tab shows and moves along.
class OnlineOrder {
  const OnlineOrder({
    required this.id,
    required this.status,
    required this.createdAt,
    required this.items,
    required this.total,
    required this.currency,
    this.number,
    this.source,
    this.orderType,
    this.customerName,
    this.customerPhone,
    this.lang,
    this.reviewToken,
    this.table,
    this.note,
    this.paid = false,
    this.deliveryFee = 0,
    this.deliveryArea,
    this.deliveryAreaAr,
  });
  final String id;
  final String status;
  final DateTime createdAt;
  final List<
    ({
      String productId,
      String name,
      String nameAr,
      double qty,
      double total,
      String? note,
    })
  >
  items;
  final double total;
  final String currency;
  final String? number;
  final String? source;
  final String? orderType;
  final String? customerName;
  final String? customerPhone;
  final String? lang;
  final String? reviewToken;
  final String? table;
  final String? note;
  final bool paid;

  /// Delivery: the area's fee (in [total]) and its name.
  final double deliveryFee;
  final String? deliveryArea;
  final String? deliveryAreaAr;
}

/// The step after [current] in an online order's progress, or null.
/// Delivery orders go ready (for delivery), on the way, delivered. With
/// [customerConfirms] (order tracking on), an order on its way has no next
/// step for the shop: the customer taps "I received my order".
String? nextOnlineStatus(
  String current, {
  String? orderType,
  bool customerConfirms = false,
}) {
  final flow = [
    'pending',
    'confirmed',
    'preparing',
    'ready',
    if (orderType == 'delivery') 'on_the_way',
    'delivered',
  ];
  final i = flow.indexOf(current);
  if (i == -1 || i == flow.length - 1) return null;
  if (customerConfirms && flow[i] == 'on_the_way') return null;
  return flow[i + 1];
}

/// An order out for delivery that waits for the customer to confirm.
bool awaitsCustomer(
  String status,
  String? orderType, {
  required bool customerConfirms,
}) => customerConfirms && orderType == 'delivery' && status == 'on_the_way';

/// Kitchen printing for print-station tills: new orders (table QR,
/// waiters' phones, online) are claimed with kitchenPrintedAt - a write
/// that only succeeds on the version just read - so each prints once even
/// with several print stations.
extension CloudSyncKitchen on LegacyShopsProtocol {
  /// Every open online order (received to ready), oldest first. Needs
  /// internet; null when it can't be reached.
  Future<List<OnlineOrder>?> fetchOpenOnlineOrders() async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return null;
    final List<Map<String, dynamic>> docs;
    try {
      docs = await _runQuery({
        'from': [
          {'collectionId': 'orders'},
        ],
        'where': {
          'compositeFilter': {
            'op': 'AND',
            'filters': [
              LegacyShopsProtocol._whereEquals('shopId', shopId),
              {
                'fieldFilter': {
                  'field': {'fieldPath': 'fulfillmentStatus'},
                  'op': 'IN',
                  'value': {
                    'arrayValue': {
                      'values': [
                        for (final s in [
                          'pending',
                          'confirmed',
                          'preparing',
                          'ready',
                          'on_the_way',
                        ])
                          {'stringValue': s},
                      ],
                    },
                  },
                },
              },
            ],
          },
        },
      }, token: token);
    } catch (_) {
      return null;
    }
    final out = <OnlineOrder>[];
    for (final d in docs) {
      final f = decodeFirestoreFields(d['fields'] as Map<String, dynamic>?);
      out.add(
        OnlineOrder(
          id: (d['name'] as String).split('/').last,
          status: f['fulfillmentStatus'] as String? ?? 'pending',
          createdAt:
              ((f['createdAt'] as DateTime?) ??
                      (f['saleDate'] as DateTime?) ??
                      DateTime.now())
                  .toLocal(),
          number: f['invoiceId'] as String?,
          source: f['source'] as String?,
          orderType: f['orderType'] as String?,
          customerName: f['customerName'] as String?,
          customerPhone: f['customerPhone'] as String?,
          lang: f['lang'] as String?,
          reviewToken: f['reviewToken'] as String?,
          table: f['tableNumber'] as String?,
          note: f['notes'] as String?,
          total: (f['totalAmount'] as num?)?.toDouble() ?? 0,
          currency: f['currency'] as String? ?? 'USD',
          paid: f['status'] == 'paid',
          deliveryFee: (f['deliveryFee'] as num?)?.toDouble() ?? 0,
          deliveryArea: (f['deliveryZone'] as Map?)?['name']?['en'] as String?,
          deliveryAreaAr:
              (f['deliveryZone'] as Map?)?['name']?['ar'] as String?,
          items: [
            for (final raw in (f['items'] as List? ?? const []))
              () {
                final it = Map<String, dynamic>.from(raw as Map);
                return (
                  productId: it['productId'] as String? ?? '',
                  name: it['productName'] as String? ?? '',
                  nameAr: it['productNameAr'] as String? ?? '',
                  qty: (it['quantity'] as num?)?.toDouble() ?? 0,
                  total: (it['total'] as num?)?.toDouble() ?? 0,
                  note: it['note'] as String?,
                );
              }(),
          ],
        ),
      );
    }
    out.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return out;
  }

  /// Moves an online order along here and in the cloud, and keeps this
  /// computer's copy (in the order history) in step.
  Future<bool> moveOnlineOrder(String orderId, String status) async {
    final ok = await setOrderFulfillment(orderId, status);
    if (ok) {
      await _db.db.update(
        'orders',
        {'fulfillment_status': status},
        where: 'cloud_id = ?',
        whereArgs: [orderId],
      );
    }
    return ok;
  }

  /// Whether customers can track orders: the plan has ORDER_TRACKING (the
  /// caller checks) and the owner hasn't turned it off. True when unknown.
  Future<bool> fetchOrderTrackingEnabled() async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return true;
    final shop = await _getDoc('shops/$shopId', token);
    return shop?['orderTrackingEnabled']?['booleanValue'] != false;
  }

  /// Turns customer order tracking on or off for the shop.
  Future<bool> setOrderTrackingEnabled(bool enabled) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return false;
    final fields = <String, dynamic>{
      'orderTrackingEnabled': {'booleanValue': enabled},
      'updatedAt': {'timestampValue': DateTime.now().toUtc().toIso8601String()},
    };
    final res = await _patch(
      Uri.parse(
        '${LegacyShopsProtocol._firestoreBase}/shops/$shopId?${firestoreUpdateMask(fields.keys.toList())}',
      ),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'fields': fields}),
    );
    return res.statusCode == 200;
  }

  /// A customer's phone from their cloud record (older orders don't carry it).
  Future<String?> customerPhoneOf(String orderId) async {
    final token = await _getValidToken();
    if (token == null) return null;
    final order = await _getDoc('orders/$orderId', token);
    final customerId = _getString(order?['customerId']);
    if (customerId == null || customerId.isEmpty) return null;
    final c = await _getDoc('customers/$customerId', token);
    if (c?['isWalkIn']?['booleanValue'] == true) return null;
    return _getString(c?['phoneNumber']);
  }

  /// Open orders placed since [since] that no till has printed yet.
  Future<List<KitchenOrderToPrint>> fetchOrdersToPrint(DateTime since) async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return const [];
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'orders'},
      ],
      'where': {
        'compositeFilter': {
          'op': 'AND',
          'filters': [
            LegacyShopsProtocol._whereEquals('shopId', shopId),
            {
              'fieldFilter': {
                'field': {'fieldPath': 'fulfillmentStatus'},
                'op': 'IN',
                'value': {
                  'arrayValue': {
                    'values': [
                      {'stringValue': 'pending'},
                      {'stringValue': 'confirmed'},
                    ],
                  },
                },
              },
            },
          ],
        },
      },
    }, token: token);
    final out = <KitchenOrderToPrint>[];
    for (final d in docs) {
      final f = decodeFirestoreFields(d['fields'] as Map<String, dynamic>?);
      if (f['kitchenPrintedAt'] != null) continue;
      final created =
          (f['createdAt'] as DateTime?) ??
          (f['saleDate'] as DateTime?) ??
          DateTime.now();
      if (created.isBefore(since)) continue;
      out.add(
        KitchenOrderToPrint(
          id: (d['name'] as String).split('/').last,
          updateTime: d['updateTime'] as String? ?? '',
          createdAt: created.toLocal(),
          table: f['tableNumber'] as String?,
          orderType: f['orderType'] as String?,
          customerName: f['customerName'] as String?,
          note: f['notes'] as String?,
          items: [
            for (final raw in (f['items'] as List? ?? const []))
              () {
                final it = Map<String, dynamic>.from(raw as Map);
                return (
                  productId: it['productId'] as String? ?? '',
                  name: it['productName'] as String? ?? '',
                  nameAr: it['productNameAr'] as String? ?? '',
                  qty: (it['quantity'] as num?)?.toDouble() ?? 0,
                  note: it['note'] as String?,
                );
              }(),
          ],
        ),
      );
    }
    out.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return out;
  }

  /// Claims [order] for this till. False when another till got it first
  /// (or the order changed since it was read).
  Future<bool> claimKitchenPrint(KitchenOrderToPrint order, String by) async {
    final token = await _getValidToken();
    if (token == null || order.updateTime.isEmpty) return false;
    final mask = firestoreUpdateMask(['kitchenPrintedAt', 'kitchenPrintedBy']);
    final res = await _patch(
      Uri.parse(
        '${LegacyShopsProtocol._firestoreBase}/orders/${order.id}?$mask'
        '&currentDocument.updateTime=${Uri.encodeQueryComponent(order.updateTime)}',
      ),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({
        'fields': encodeFirestoreFields({
          'kitchenPrintedAt': DateTime.now(),
          'kitchenPrintedBy': by,
        }),
      }),
    );
    if (res.statusCode != 200) {
      debugPrint(
        '[CloudSync] claimKitchenPrint: ${res.statusCode} ${res.body}',
      );
    }
    return res.statusCode == 200;
  }

  /// Gives back a claim when printing failed, so it's tried again.
  Future<void> releaseKitchenPrint(String orderId) async {
    final token = await _getValidToken();
    if (token == null) return;
    await _patch(
      Uri.parse(
        '${LegacyShopsProtocol._firestoreBase}/orders/$orderId?'
        '${firestoreUpdateMask(['kitchenPrintedAt', 'kitchenPrintedBy'])}',
      ),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'fields': <String, dynamic>{}}),
    );
  }
}

/// The daily summary (web/phone setting; made by the server each day).
extension CloudSyncDailySummary on LegacyShopsProtocol {
  /// Today so far, worked out now by the server. Needs internet.
  Future<Map<String, dynamic>> previewDailySummary() async {
    final shopId = await getLinkedShopId();
    if (shopId == null) throw Exception('Not linked.');
    return _callFunction('previewDailySummary', {'shopId': shopId});
  }

  /// The last 30 days' summaries, newest first. Needs internet.
  Future<List<Map<String, dynamic>>> fetchDailySummaries() async {
    final token = await _getValidToken();
    final shopId = await getLinkedShopId();
    if (token == null || shopId == null) return const [];
    final docs = await _runQuery({
      'from': [
        {'collectionId': 'dailySummaries'},
      ],
      'where': LegacyShopsProtocol._whereEquals('shopId', shopId),
      'orderBy': [
        {
          'field': {'fieldPath': 'date'},
          'direction': 'DESCENDING',
        },
      ],
      'limit': 30,
    }, token: token);
    return [
      for (final d in docs)
        decodeFirestoreFields(d['fields'] as Map<String, dynamic>?),
    ];
  }
}
