/// Expiry dates and batches - the same rules as the web
/// (src/features/products/domain/expiry.js) and Cave Restaurants.
///
/// A product can carry batches: [{id, lot, qty, expiresAt: 'yyyy-MM-dd'}].
/// Sales keep reducing stockQuantity as before; the report works out what is
/// left of each batch by selling the earliest-expiring stock first, so the
/// stock on hand sits in the latest batches.
library;

DateTime? parseDay(Object? value) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch('${value ?? ''}');
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), 12);
}

/// Whole days from [now] to [expiresAt]; negative when already expired.
int? daysLeft(Object? expiresAt, {DateTime? now}) {
  final d = parseDay(expiresAt);
  if (d == null) return null;
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day, 12);
  return d.difference(today).inHours ~/ 24 +
      ((d.difference(today).inHours % 24) >= 12 ? 1 : 0);
}

String expiryState(int? days, {int soonDays = 30}) =>
    days == null
        ? 'ok'
        : (days < 0 ? 'expired' : (days <= soonDays ? 'soon' : 'ok'));

class BatchLeft {
  BatchLeft(this.lot, this.expiresAt, this.qty, this.days, this.state);
  final String lot;
  final String expiresAt;
  final double qty;
  final int? days;
  final String state;
}

double _num(Object? v) => v is num ? v.toDouble() : 0;

/// What is left of each batch of a product with [stock] on hand, earliest
/// expiry first.
List<BatchLeft> remainingBatches(
  List<dynamic>? batches,
  double stock, {
  DateTime? now,
  int soonDays = 30,
}) {
  final valid = [
    for (final b in batches ?? const [])
      if (b is Map && _num(b['qty']) > 0 && parseDay(b['expiresAt']) != null) b,
  ]..sort((a, b) => '${b['expiresAt']}'.compareTo('${a['expiresAt']}'));
  var left = stock > 0 ? stock : 0.0;
  final out = <BatchLeft>[];
  for (final b in valid) {
    if (left <= 0) break;
    final qty = _num(b['qty']) < left ? _num(b['qty']) : left;
    left -= qty;
    final days = daysLeft(b['expiresAt'], now: now);
    out.add(
      BatchLeft(
        '${b['lot'] ?? ''}',
        '${b['expiresAt']}'.substring(0, 10),
        qty,
        days,
        expiryState(days, soonDays: soonDays),
      ),
    );
  }
  out.sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
  return out;
}

/// Batches as saved: a valid date and a positive quantity only.
List<Map<String, dynamic>> cleanBatches(List<dynamic> batches) =>
    [
      for (final b in batches)
        if (b is Map && _num(b['qty']) > 0 && parseDay(b['expiresAt']) != null)
          {
            'id':
                b['id'] ??
                'b${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
            'lot':
                '${b['lot'] ?? ''}'.length > 40
                    ? '${b['lot']}'.substring(0, 40)
                    : '${b['lot'] ?? ''}',
            'qty': _num(b['qty']),
            'expiresAt': '${b['expiresAt']}'.substring(0, 10),
          },
    ].take(50).toList();
