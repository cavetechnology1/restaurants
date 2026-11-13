import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/money.dart';

/// A currency amount, as entered by the cashier - never negative.
class MoneyLine {
  const MoneyLine({required this.currencyCode, required this.amount});
  final String currencyCode;
  final double amount;
}

/// The result of totting up what was tendered against what was owed, in
/// mixed currencies (see order_tenders' table comment in app_database.dart
/// for why this exists: a customer paying in one currency and getting
/// change in another, common wherever two currencies circulate side by
/// side). All totals are in the shop's base currency, so they can be
/// compared directly against an order's existing total/due amounts.
class TenderCalculation {
  const TenderCalculation({
    required this.totalDueInBase,
    required this.totalTenderedInBase,
    required this.totalChangeInBase,
    required this.netPaidInBase,
    this.decimalPlaces = 2,
  });

  final double totalDueInBase;
  final double totalTenderedInBase;
  final double totalChangeInBase;
  final int decimalPlaces;
  MoneyPrecision get _precision => MoneyPrecision(decimalPlaces);

  /// What the order should record as paid: tendered minus change given
  /// back - exactly what a single-amount payment already meant, just now
  /// possibly assembled from several currencies instead of one.
  final double netPaidInBase;

  /// Still owed after tender and change are netted out (0 if covered).
  double get remainingDueInBase => _precision.value(
    (_precision.units(totalDueInBase) - _precision.units(netPaidInBase)).clamp(
      0,
      9007199254740991,
    ),
  );

  /// More was handed over than change given back and the total due -
  /// i.e. the till is short-changing the customer. Blocks checkout; the
  /// cashier must add more change or reduce a tender line instead.
  bool get changeOwedButNotGiven =>
      _precision.units(totalTenderedInBase) - _precision.units(totalDueInBase) >
      _precision.units(totalChangeInBase);

  bool get isFullyPaid => remainingDueInBase <= 0 && !changeOwedButNotGiven;
}

TenderCalculation calculateTender({
  required double totalDueInBase,
  required List<MoneyLine> tenders,
  required List<MoneyLine> change,
  required List<CurrencyEntity> currencies,
  required String baseCurrencyCode,
}) {
  final precision = MoneyPrecision(
    currencyByCode(currencies, baseCurrencyCode)?.decimalPlaces ??
        currencyPreset(baseCurrencyCode)?.decimalPlaces ??
        2,
  );
  double toBase(MoneyLine line) =>
      line.amount == 0
          ? 0
          : convertAmountStrict(
            amount: line.amount,
            fromCode: line.currencyCode,
            toCode: baseCurrencyCode,
            currencies: currencies,
          );

  final tenderedInBase = precision.round(
    tenders.fold<double>(0, (sum, l) => sum + toBase(l)),
  );
  final changeInBase = precision.round(
    change.fold<double>(0, (sum, l) => sum + toBase(l)),
  );

  return TenderCalculation(
    totalDueInBase: totalDueInBase,
    totalTenderedInBase: tenderedInBase,
    totalChangeInBase: changeInBase,
    netPaidInBase: precision.value(
      precision.units(tenderedInBase) - precision.units(changeInBase),
    ),
    decimalPlaces: precision.places,
  );
}

/// Builds the order_tenders rows to persist for one sale - only ever called
/// once [TenderCalculation.isFullyPaid] (or a deliberate due/partial sale)
/// has already been confirmed by the caller. Lines with a zero amount are
/// dropped (an unused currency field left at 0 shouldn't become a row).
List<OrderTenderEntity> buildTenderRows({
  required int orderId,
  required List<MoneyLine> tenders,
  required List<MoneyLine> change,
  required List<CurrencyEntity> currencies,
  required String baseCurrencyCode,
}) {
  double toBase(MoneyLine line) => convertAmountStrict(
    amount: line.amount,
    fromCode: line.currencyCode,
    toCode: baseCurrencyCode,
    currencies: currencies,
  );

  final rows = <OrderTenderEntity>[];
  for (final line in tenders) {
    if (line.amount <= 0) continue;
    rows.add(
      OrderTenderEntity(
        id: 0,
        orderId: orderId,
        kind: 'tender',
        currencyCode: line.currencyCode,
        amount: line.amount,
        amountInBase: toBase(line),
      ),
    );
  }
  for (final line in change) {
    if (line.amount <= 0) continue;
    rows.add(
      OrderTenderEntity(
        id: 0,
        orderId: orderId,
        kind: 'change',
        currencyCode: line.currencyCode,
        amount: line.amount,
        amountInBase: toBase(line),
      ),
    );
  }
  return rows;
}

/// True if the tender rows for one sale span more than one currency (across
/// both what was received and what was given back) - the desktop-wide
/// signal for showing "mixed" instead of "cash" (see OrderEntity.
/// paymentMethod's doc comment, which already anticipated this value).
bool isMixedCurrencyTender(List<MoneyLine> tenders, List<MoneyLine> change) {
  final codes = {
    ...tenders.map((l) => l.currencyCode),
    ...change.map((l) => l.currencyCode),
  };
  return codes.length > 1;
}
