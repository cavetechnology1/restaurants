import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../database/app_database.dart';
import '../models/entities.dart';
import '../utils/order_date_time.dart';
import '../utils/saved_money.dart';
import '../utils/search_text.dart';

typedef OrderHistoryFilter =
    ({DateTime? from, String method, String search, String customerReference});

typedef OrderHistoryRow =
    ({OrderEntity order, String customerLabel, bool usedCurrentCustomerName});

typedef OrderHistoryCurrency =
    ({String code, int count, String? total, String? due});

typedef _HistoryScope = ({String where, List<Object> args});
typedef _HistorySnapshot =
    ({
      Database database,
      int local,
      int external,
      OrderHistoryFilter filter,
      bool includeArchived,
      int? userId,
    });

class OrderHistoryOverview {
  const OrderHistoryOverview({
    this.count = 0,
    this.methods = const [],
    this.currencies = const [],
    this.missingCurrency = 0,
  }) : _snapshot = null;

  const OrderHistoryOverview._({
    required this.count,
    required this.methods,
    required this.currencies,
    required this.missingCurrency,
    required _HistorySnapshot snapshot,
  }) : _snapshot = snapshot;

  final int count;
  final List<String> methods;
  final List<OrderHistoryCurrency> currencies;
  final int missingCurrency;
  final _HistorySnapshot? _snapshot;
}

typedef OrderHistoryQuery = ({OrderHistoryFilter filter, int page, int size});

typedef OrderHistoryPage =
    ({OrderHistoryOverview overview, int page, List<OrderHistoryRow> rows});

SavedMoneyPrecision orderHistoryPrecision(OrderEntity order) =>
    SavedMoneyPrecision(order.currencyDecimalPlaces, [
      order.totalAmount,
      order.paidAmount,
      order.dueAmount,
    ]);

class OrderHistoryService {
  static const _batchSize = 512;

  Future<OrderHistoryOverview> overview(
    OrderHistoryFilter filter, {
    required bool includeArchived,
    int? userId,
    bool Function()? isCancelled,
  }) async {
    final database = AppDatabase.instance.db;
    final scope = _scope(includeArchived: includeArchived, userId: userId);
    return database.transaction((txn) async {
      final snapshot = await _snapshot(
        database,
        txn,
        filter,
        includeArchived,
        userId,
      );
      return _overview(txn, snapshot, scope, isCancelled);
    }, exclusive: false);
  }

  Future<OrderHistoryPage> page(
    OrderHistoryQuery query, {
    required bool includeArchived,
    required OrderHistoryOverview cached,
    int? userId,
    bool Function()? isCancelled,
  }) async {
    if (query.page < 0 || query.size < 1 || query.size > 100) {
      throw ArgumentError('Invalid order history page');
    }
    final database = AppDatabase.instance.db;
    final scope = _scope(includeArchived: includeArchived, userId: userId);
    return database.transaction((txn) async {
      final snapshot = await _snapshot(
        database,
        txn,
        query.filter,
        includeArchived,
        userId,
      );
      final overview =
          cached._snapshot == snapshot
              ? cached
              : await _overview(txn, snapshot, scope, isCancelled);
      if (overview.count == 0 || isCancelled?.call() == true) {
        return (overview: overview, page: 0, rows: const <OrderHistoryRow>[]);
      }
      final page = query.page.clamp(0, (overview.count - 1) ~/ query.size);
      final rows = await _pageRows(
        txn,
        query.filter,
        scope,
        page * query.size,
        query.size,
        isCancelled,
      );
      return (overview: overview, page: page, rows: rows);
    }, exclusive: false);
  }

  Future<_HistorySnapshot> _snapshot(
    Database database,
    Transaction txn,
    OrderHistoryFilter filter,
    bool includeArchived,
    int? userId,
  ) async {
    // sqflite uses BEGIN IMMEDIATE here, keeping the snapshot and the page
    // consistent. The connection identity also fences a closed/reopened DB.
    final counters =
        (await txn.rawQuery(
          'SELECT total_changes() AS local_changes, data_version FROM pragma_data_version',
        )).single;
    return (
      database: database,
      local: counters['local_changes'] as int,
      external: counters['data_version'] as int,
      filter: filter,
      includeArchived: includeArchived,
      userId: userId,
    );
  }

  Future<OrderHistoryOverview> _overview(
    Transaction txn,
    _HistorySnapshot snapshot,
    _HistoryScope scope,
    bool Function()? isCancelled,
  ) async {
    if (isCancelled?.call() == true) return const OrderHistoryOverview();
    final methods = await txn.rawQuery(
      'SELECT DISTINCT o.payment_method FROM orders o '
      "WHERE ${scope.where} AND o.payment_method <> '' ORDER BY o.payment_method",
      scope.args,
    );
    final currencies = <String, _HistoryCurrencyTotals>{};
    var count = 0;
    var missingCurrency = 0;
    // A summary covers all matching receipts. Materialize each bounded
    // batch only as it is read, using the same rules as the visible rows.
    await for (final row in _matchingRows(
      txn,
      snapshot.filter,
      scope,
      isCancelled,
    )) {
      count++;
      final currency = row['currency_code'] as String;
      if (currency.trim().isEmpty) {
        missingCurrency++;
      } else {
        final places = row['currency_decimal_places'] as int?;
        (currencies[currency] ??= _HistoryCurrencyTotals(places)).add(
          places,
          (row['total_amount'] as num).toDouble(),
          (row['paid_amount'] as num).toDouble(),
          (row['due_amount'] as num).toDouble(),
        );
      }
    }
    if (isCancelled?.call() == true) return const OrderHistoryOverview();
    return OrderHistoryOverview._(
      snapshot: snapshot,
      count: count,
      methods:
          methods.map((row) => row['payment_method'] as String).toList()
            ..sort(),
      currencies:
          currencies.entries
              .map((entry) => entry.value.summary(entry.key))
              .toList(),
      missingCurrency: missingCurrency,
    );
  }

  Future<List<OrderHistoryRow>> _pageRows(
    Transaction txn,
    OrderHistoryFilter filter,
    _HistoryScope scope,
    int offset,
    int size,
    bool Function()? isCancelled,
  ) async {
    if (filter.from == null && filter.search.isEmpty) {
      final paymentFilter = filter.method != 'all';
      final rows = await txn.rawQuery(
        '$_rowQuery WHERE ${scope.where} '
        '${paymentFilter ? 'AND o.payment_method = ? ' : ''}'
        'ORDER BY o.created_at DESC, o.id DESC LIMIT ? OFFSET ?',
        [...scope.args, if (paymentFilter) filter.method, size, offset],
      );
      return rows.map((raw) => _readRow(raw, filter)).toList();
    }
    final ids = <int>[];
    var remaining = offset;
    await for (final row in _matchingRows(txn, filter, scope, isCancelled)) {
      if (remaining > 0) {
        remaining--;
        continue;
      }
      ids.add(row['id'] as int);
      if (ids.length == size) break;
    }
    if (ids.isEmpty || isCancelled?.call() == true) return [];
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await txn.rawQuery(
      '$_rowQuery WHERE o.id IN ($placeholders) '
      'ORDER BY o.created_at DESC, o.id DESC',
      ids,
    );
    return rows.map((raw) => _readRow(raw, filter)).toList();
  }

  static const _customersJoin =
      'FROM orders o LEFT JOIN customers c ON c.id = o.customer_id';
  static const _rowQuery =
      'SELECT o.*, c.name AS history_current_customer $_customersJoin';
  static const _filterQuery = '''
    SELECT o.id, o.created_at, o.customer_id, o.customer_name,
           COALESCE(o.remote_receipt_number, o.receipt_number) AS history_receipt,
           o.payment_method, o.status, o.total_amount, o.paid_amount,
           o.due_amount, o.currency_code, o.currency_decimal_places,
           c.name AS history_current_customer
    $_customersJoin
  ''';

  _HistoryScope _scope({required bool includeArchived, required int? userId}) {
    final conditions = [
      if (!includeArchived) 'o.is_archived = 0',
      if (userId != null) 'o.user_id = ?',
    ];
    return (
      where: conditions.isEmpty ? '1' : conditions.join(' AND '),
      args: [if (userId != null) userId],
    );
  }

  Stream<Map<String, Object?>> _matchingRows(
    DatabaseExecutor db,
    OrderHistoryFilter filter,
    _HistoryScope scope,
    bool Function()? isCancelled,
  ) async* {
    String? beforeDate;
    int? beforeId;
    final paymentFilter = filter.method != 'all';
    while (isCancelled?.call() != true) {
      // The existing date indexes support this order. The ID breaks ties
      // between receipts created in the same second without skipping rows.
      final batch = await db.rawQuery(
        '$_filterQuery WHERE ${scope.where} '
        '${paymentFilter ? 'AND o.payment_method = ? ' : ''}'
        '${beforeDate == null ? '' : 'AND (o.created_at, o.id) < (?, ?) '}'
        'ORDER BY o.created_at DESC, o.id DESC LIMIT ?',
        [
          ...scope.args,
          if (paymentFilter) filter.method,
          if (beforeDate != null) ...[beforeDate, beforeId],
          _batchSize,
        ],
      );
      if (isCancelled?.call() == true) return;
      for (final raw in batch) {
        final from = filter.from;
        if (from != null) {
          final date = parseOrderLocalDateTime(raw['created_at'] as String);
          if (date == null || date.isBefore(from)) continue;
        }
        if (_matchesSearch(filter, raw)) yield raw;
      }
      if (batch.length < _batchSize) return;
      beforeDate = batch.last['created_at'] as String;
      beforeId = batch.last['id'] as int;
    }
  }

  OrderHistoryRow _readRow(
    Map<String, Object?> raw,
    OrderHistoryFilter filter,
  ) {
    final customer = _customerName(raw, filter);
    return (
      order: OrderEntity.fromMap(raw),
      customerLabel: customer.label,
      usedCurrentCustomerName: customer.usedCurrent,
    );
  }

  ({String label, bool usedCurrent}) _customerName(
    Map<String, Object?> raw,
    OrderHistoryFilter filter,
  ) {
    final saved = raw['customer_name'] as String?;
    if (saved != null && saved.trim().isNotEmpty) {
      return (label: saved, usedCurrent: false);
    }
    final id = raw['customer_id'];
    if (id == null) return (label: '—', usedCurrent: false);
    final current = (raw['history_current_customer'] as String?)?.trim();
    if (current != null && current.isNotEmpty) {
      return (label: current, usedCurrent: true);
    }
    return (
      label: filter.customerReference.replaceAll('{id}', '$id'),
      usedCurrent: false,
    );
  }

  bool _matchesSearch(OrderHistoryFilter filter, Map<String, Object?> row) {
    final search = filter.search;
    if (search.isEmpty ||
        (row['history_receipt'] as String).toLowerCase().contains(search) ||
        (row['payment_method'] as String).toLowerCase().contains(search) ||
        (row['status'] as String).toLowerCase().contains(search)) {
      return true;
    }
    final total = (row['total_amount'] as num).toDouble();
    if (total.toStringAsFixed(2).contains(search)) return true;
    final precision =
        SavedMoneyPrecision(row['currency_decimal_places'] as int?, [
          total,
          (row['paid_amount'] as num).toDouble(),
          (row['due_amount'] as num).toDouble(),
        ]);
    return precision.formatNumber(total).toLowerCase().contains(search) ||
        matchesSearch(search, [_customerName(row, filter).label]);
  }
}

class _HistoryCurrencyTotals {
  _HistoryCurrencyTotals(this.places)
    : _total = SavedMoneyAccumulator(places),
      _due = SavedMoneyAccumulator(places);

  final int? places;
  final SavedMoneyAccumulator _total;
  final SavedMoneyAccumulator _due;
  int _count = 0;
  bool _compatible = true;

  void add(int? savedPlaces, double total, double paid, double due) {
    _count++;
    if (!_compatible) return;
    _compatible =
        savedPlaces == places &&
        SavedMoneyPrecision(places, [total, paid, due]).usable;
    if (_compatible) {
      _total.add(total);
      // A negative due cannot cancel another receipt's outstanding balance.
      _due.add(due > 0 ? due : 0.0);
    }
  }

  OrderHistoryCurrency summary(String code) => (
    code: code,
    count: _count,
    total: _compatible ? _total.formatted : null,
    due: _compatible ? _due.formatted : null,
  );
}
