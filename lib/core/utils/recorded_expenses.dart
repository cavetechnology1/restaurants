import '../services/expense_service.dart';
import 'recorded_money_aggregation.dart';

class RecordedExpenseSummary {
  RecordedExpenseSummary(
    this.count,
    this.unknownCount,
    List<RecordedCurrencyTotals> currencies,
  ) : currencies = List.unmodifiable(currencies);
  final int count, unknownCount;
  final List<RecordedCurrencyTotals> currencies;
  bool get complete =>
      unknownCount == 0 && currencies.every((c) => c.available);
}

RecordedExpenseSummary summarizeRecordedExpenses(
  Iterable<LocalExpense> expenses,
) {
  final rows = expenses.toList();
  final totals = aggregateRecordedMoney(
    rows.map(
      (e) => RecordedMoneySource(
        currencyCode: e.currencyCode ?? '',
        precision: e.currencyDecimalPlaces,
        amounts: {'expenses': e.amount},
        qualified: e.amount.isFinite && e.amount > 0,
      ),
    ),
  );
  return RecordedExpenseSummary(
    rows.length,
    rows
        .where(
          (e) =>
              e.currencyCode == null ||
              e.currencyCode!.trim().isEmpty ||
              e.currencyDecimalPlaces == null,
        )
        .length,
    totals,
  );
}
