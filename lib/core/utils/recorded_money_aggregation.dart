import 'saved_money.dart';

/// Read-only recorded units. No catalogue, exchange-rate or display fallback.
class RecordedMoneySource {
  RecordedMoneySource({
    required this.currencyCode,
    required this.precision,
    required Map<String, Object?> amounts,
    this.isSale = true,
    this.qualified = true,
  }) : amounts = Map.unmodifiable(amounts);
  final String currencyCode;
  final Object? precision;
  final Map<String, Object?> amounts;
  final bool isSale, qualified;
}

class RecordedCurrencyTotals {
  RecordedCurrencyTotals({
    required this.currencyCode,
    required this.precision,
    required this.entryCount,
    required this.saleCount,
    required this.unavailableCount,
    required this.available,
    Map<String, String> amounts = const {},
  }) : amounts = Map.unmodifiable(amounts);
  final String currencyCode;
  final int? precision;
  final int entryCount, saleCount, unavailableCount;
  final bool available;
  final Map<String, String> amounts;
  int get returnCount => entryCount - saleCount;
  String? get revenue => amounts['revenue'];
  String? get discount => amounts['discount'];
  String? get tax => amounts['tax'];
  String? get paid => amounts['paid'];
  String? get due => amounts['due'];
  BigInt? get revenueMinorUnits =>
      revenue == null ? null : BigInt.parse(revenue!.replaceAll('.', ''));
}

List<RecordedCurrencyTotals> aggregateRecordedMoney(
  Iterable<RecordedMoneySource> entries,
) {
  final groups = <String, List<RecordedMoneySource>>{};
  for (final e in entries) {
    (groups[e.currencyCode] ??= []).add(e);
  }
  final result = <RecordedCurrencyTotals>[];
  for (final code in groups.keys.toList()..sort()) {
    final rows = groups[code]!;
    final raw = rows.first.precision;
    final precision = raw is int && raw >= 0 && raw <= 4 ? raw : null;
    final fields = rows.expand((e) => e.amounts.keys).toSet();
    var valid =
        code.trim().isNotEmpty && precision != null && fields.isNotEmpty;
    for (final row in rows) {
      valid =
          valid &&
          row.qualified &&
          row.precision is int &&
          row.precision == precision &&
          fields.every((field) => row.amounts[field] is num);
      if (valid) {
        valid =
            SavedMoneyPrecision(
              precision,
              fields.map((f) => (row.amounts[f] as num).toDouble()),
            ).usable;
      }
    }
    final values = <String, String>{};
    if (valid) {
      for (final field in fields) {
        final sum = sumSavedMoney(
          rows.map((r) => (r.amounts[field] as num).toDouble()),
          precision,
        );
        if (sum == null) {
          valid = false;
          break;
        }
        values[field] = sum;
      }
    }
    result.add(
      RecordedCurrencyTotals(
        currencyCode: code,
        precision: precision,
        entryCount: rows.length,
        saleCount: rows.where((r) => r.isSale).length,
        unavailableCount: valid ? 0 : rows.length,
        available: valid,
        amounts: valid ? values : const {},
      ),
    );
  }
  return List.unmodifiable(result);
}

class RecordedDailyBucket {
  RecordedDailyBucket({
    required this.day,
    required List<RecordedCurrencyTotals> currencies,
  }) : currencies = List.unmodifiable(currencies);
  final String day;
  final List<RecordedCurrencyTotals> currencies;
}

class RecordedMethodBucket {
  RecordedMethodBucket({
    required this.method,
    required this.saleCount,
    required List<RecordedCurrencyTotals> currencies,
  }) : currencies = List.unmodifiable(currencies);
  final String method;
  final int saleCount;
  final List<RecordedCurrencyTotals> currencies;
}

class RecordedPeriod {
  RecordedPeriod({
    required this.saleCount,
    required this.entryCount,
    this.undatedEntryCount = 0,
    required List<RecordedCurrencyTotals> currencies,
    required List<RecordedDailyBucket> daily,
    required List<RecordedMethodBucket> methods,
  }) : currencies = List.unmodifiable(currencies),
       daily = List.unmodifiable(daily),
       methods = List.unmodifiable(methods);
  final int saleCount, entryCount, undatedEntryCount;
  final List<RecordedCurrencyTotals> currencies;
  final List<RecordedDailyBucket> daily;
  final List<RecordedMethodBucket> methods;
  int get returnCount => entryCount - saleCount;
  bool get complete =>
      undatedEntryCount == 0 && currencies.every((c) => c.available);
}

class RecordedProductLeader {
  RecordedProductLeader({
    required this.identity,
    required this.name,
    required this.quantity,
    required this.lineCount,
    required this.unavailableQuantityCount,
    this.aggregationComplete = true,
    required List<RecordedCurrencyTotals> currencies,
  }) : currencies = List.unmodifiable(currencies);
  final String identity, name;
  final double? quantity;
  final int lineCount, unavailableQuantityCount;
  final List<RecordedCurrencyTotals> currencies;

  /// False when missing source namespace permits only per-line identity.
  final bool aggregationComplete;
  bool get complete =>
      aggregationComplete &&
      quantity != null &&
      currencies.every((c) => c.available);
}

class RecordedCustomerLeader {
  const RecordedCustomerLeader({
    required this.customerId,
    required this.name,
    required this.rank,
    required this.totals,
  });
  final int customerId;
  final String name;
  final int? rank;
  final RecordedCurrencyTotals totals;
}

class RecordedCustomerCurrencyLeaders {
  RecordedCustomerCurrencyLeaders({
    required this.currencyCode,
    required this.rankingAvailable,
    required this.customerCount,
    required this.unavailableCount,
    required List<RecordedCustomerLeader> customers,
  }) : customers = List.unmodifiable(customers);
  final String currencyCode;
  final bool rankingAvailable;
  final int customerCount, unavailableCount;
  final List<RecordedCustomerLeader> customers;
  bool get complete => rankingAvailable;
}

class RecordedLeaders {
  RecordedLeaders({
    required List<RecordedProductLeader> products,
    required List<RecordedCustomerCurrencyLeaders> customers,
    required this.incompleteImportedCount,
    required this.unavailableProductCount,
  }) : products = List.unmodifiable(products),
       customers = List.unmodifiable(customers);
  final List<RecordedProductLeader> products;
  final List<RecordedCustomerCurrencyLeaders> customers;
  final int incompleteImportedCount, unavailableProductCount;
  bool get complete =>
      incompleteImportedCount == 0 &&
      unavailableProductCount == 0 &&
      customers.every((c) => c.complete);
}
