class RecordedProfitRow {
  const RecordedProfitRow({
    required this.key,
    required this.name,
    required this.quantity,
    this.sales,
    this.estimatedCost,
    this.estimatedProfit,
    required this.unknownCostCount,
    required this.estimatedCostCount,
  });
  final String key, name;
  final double? quantity;
  final String? sales, estimatedCost, estimatedProfit;
  final int unknownCostCount, estimatedCostCount;
  String? get profit => estimatedCostCount == 0 ? estimatedProfit : null;
}

class RecordedProfitCurrency {
  RecordedProfitCurrency({
    required this.currencyCode,
    required this.precision,
    required this.sourceCount,
    required this.sales,
    required this.expenses,
    required this.profit,
    required this.estimatedCost,
    required this.estimatedProfit,
    required this.netProfit,
    required this.estimatedNetProfit,
    required this.unknownCostCount,
    required this.estimatedCostCount,
    required this.complete,
    required List<RecordedProfitRow> byProduct,
    required List<RecordedProfitRow> byCategory,
    required List<RecordedProfitRow> byDay,
  }) : byProduct = List.unmodifiable(byProduct),
       byCategory = List.unmodifiable(byCategory),
       byDay = List.unmodifiable(byDay);
  final String currencyCode;
  final int? precision;
  final int sourceCount, unknownCostCount, estimatedCostCount;
  final String? sales,
      expenses,
      profit,
      estimatedCost,
      estimatedProfit,
      netProfit,
      estimatedNetProfit;
  final bool complete;
  final List<RecordedProfitRow> byProduct, byCategory, byDay;
}

class RecordedProfitReport {
  RecordedProfitReport({
    required this.saleCount,
    required this.returnCount,
    required this.unknownExpenseCount,
    required this.unavailableSourceCount,
    required List<RecordedProfitCurrency> currencies,
  }) : currencies = List.unmodifiable(currencies);
  final int saleCount, returnCount, unknownExpenseCount, unavailableSourceCount;
  final List<RecordedProfitCurrency> currencies;
  bool get complete =>
      unknownExpenseCount == 0 &&
      unavailableSourceCount == 0 &&
      currencies.every((c) => c.complete);
}
