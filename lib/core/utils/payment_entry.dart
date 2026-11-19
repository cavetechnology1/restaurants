import '../models/entities.dart';
import 'cash_tender.dart';
import 'currency_utils.dart';
import 'money.dart';

typedef CardPaymentResult =
    ({double originalAmount, double amountInBase, double paidAmountInBase});

/// A new external-payment quote uses explicit current/frozen currency metadata.
/// Formatting keeps the established physical quote policy; no payment is made.
double physicalPaymentQuote({
  required double totalInBase,
  required String baseCurrency,
  required String paymentCurrency,
  required List<CurrencyEntity> currencies,
}) {
  final base = requireCashCurrency(baseCurrency, currencies);
  final payment = requireCashCurrency(paymentCurrency, currencies);
  if (!fitsCashAmount(totalInBase, base.decimalPlaces)) {
    throw ArgumentError('Invalid payment total');
  }
  final converted = convertAmountStrict(
    amount: totalInBase,
    fromCode: baseCurrency,
    toCode: paymentCurrency,
    currencies: currencies,
  );
  if (!converted.isFinite || converted < 0) {
    throw ArgumentError('Invalid payment quote');
  }
  MoneyPrecision(payment.decimalPlaces).units(converted);
  final quote = double.parse(formatAmount(converted, currency: payment));
  if (!fitsCashAmount(quote, payment.decimalPlaces)) {
    throw ArgumentError('Unrepresentable physical payment quote');
  }
  return quote;
}

/// Record an already-confirmed physical card amount. Normalize representation
/// noise only after proving the original fits its own currency minor units, then
/// canonicalize its base conversion. Partial/overpaid amounts remain caller policy.
CardPaymentResult observedCardPayment({
  required double originalAmount,
  required String baseCurrency,
  required String paymentCurrency,
  required List<CurrencyEntity> currencies,
}) {
  final base = requireCashCurrency(baseCurrency, currencies);
  final payment = requireCashCurrency(paymentCurrency, currencies);
  if (!fitsCashAmount(originalAmount, payment.decimalPlaces)) {
    throw ArgumentError('Invalid original card amount');
  }
  final physical = MoneyPrecision(payment.decimalPlaces).round(originalAmount);
  final converted = convertAmountStrict(
    amount: physical,
    fromCode: paymentCurrency,
    toCode: baseCurrency,
    currencies: currencies,
  );
  if (!converted.isFinite || converted < 0) {
    throw ArgumentError('Invalid card conversion');
  }
  final canonical = MoneyPrecision(base.decimalPlaces).round(converted);
  if (!fitsCashAmount(canonical, base.decimalPlaces)) {
    throw ArgumentError('Unrepresentable canonical card amount');
  }
  return (
    originalAmount: physical,
    amountInBase: converted,
    paidAmountInBase: canonical,
  );
}
