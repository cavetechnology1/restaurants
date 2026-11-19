import 'package:flutter/material.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/models/entities.dart';
import '../../core/utils/cash_tender.dart';
import '../../core/utils/currency_utils.dart';
import '../../core/utils/payment_entry.dart';
export '../../core/utils/payment_entry.dart' show CardPaymentResult;

/// Records an observed terminal payment. It never charges or opens a provider.
Future<CardPaymentResult?> showCardPaymentDialog({
  required BuildContext context,
  required double totalInBase,
  required String baseCurrency,
  required String paymentCurrency,
  required List<CurrencyEntity> currencies,
  String? title,
  String? guidance,
}) => showDialog<CardPaymentResult>(
  context: context,
  builder:
      (_) => _CardPaymentDialog(
        totalInBase: totalInBase,
        baseCurrency: baseCurrency,
        paymentCurrency: paymentCurrency,
        currencies: List<CurrencyEntity>.unmodifiable(currencies),
        title: title,
        guidance: guidance,
      ),
);

class _CardPaymentDialog extends StatefulWidget {
  const _CardPaymentDialog({
    required this.totalInBase,
    required this.baseCurrency,
    required this.paymentCurrency,
    required this.currencies,
    this.title,
    this.guidance,
  });
  final double totalInBase;
  final String baseCurrency, paymentCurrency;
  final List<CurrencyEntity> currencies;
  final String? title, guidance;
  @override
  State<_CardPaymentDialog> createState() => _CardPaymentDialogState();
}

class _CardPaymentDialogState extends State<_CardPaymentDialog> {
  late final TextEditingController _amount;
  double? _quotedTotal;
  @override
  void initState() {
    super.initState();
    var initial = '';
    try {
      final quote = physicalPaymentQuote(
        totalInBase: widget.totalInBase,
        baseCurrency: widget.baseCurrency,
        paymentCurrency: widget.paymentCurrency,
        currencies: widget.currencies,
      );
      _quotedTotal = quote;
      initial = formatAmount(
        quote,
        currency: requireCashCurrency(
          widget.paymentCurrency,
          widget.currencies,
        ),
      );
    } on ArgumentError {
      // Missing metadata stays a visible blocked state, never a money fallback.
    }
    _amount = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    _amount.addListener(_changed);
  }

  void _changed() => setState(() {});
  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  ({CardPaymentResult? result, String? error}) _review(AppLocalizations t) {
    late final CurrencyEntity payment;
    try {
      payment = requireCashCurrency(widget.paymentCurrency, widget.currencies);
      requireCashCurrency(widget.baseCurrency, widget.currencies);
      physicalPaymentQuote(
        totalInBase: widget.totalInBase,
        baseCurrency: widget.baseCurrency,
        paymentCurrency: widget.paymentCurrency,
        currencies: widget.currencies,
      );
    } on ArgumentError {
      return (result: null, error: t.tr('cashTenderCurrencyUnavailable'));
    }
    final amount = double.tryParse(_amount.text.trim());
    if (amount == null || !fitsCashAmount(amount, payment.decimalPlaces)) {
      return (
        result: null,
        error: t
            .tr('cashTenderAmountInvalid')
            .replaceAll('{currency}', payment.code)
            .replaceAll('{places}', '${payment.decimalPlaces}'),
      );
    }
    try {
      return (
        result: observedCardPayment(
          originalAmount: amount,
          baseCurrency: widget.baseCurrency,
          paymentCurrency: widget.paymentCurrency,
          currencies: widget.currencies,
        ),
        error: null,
      );
    } on ArgumentError {
      return (result: null, error: t.tr('invalidOrderAmounts'));
    }
  }

  void _confirm() {
    final review = _review(AppLocalizations.of(context));
    if (review.result == null) return;
    Navigator.pop(context, review.result);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context),
        review = _review(AppLocalizations.of(context));
    return AlertDialog(
      title: Text(widget.title ?? t.tr('cardPaymentRecordTitle')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.guidance ?? t.tr('cardPaymentRecordBody')),
              if (_quotedTotal != null) ...[
                const SizedBox(height: 12),
                Text(
                  '${t.tr('total')}: ${formatMoney(_quotedTotal!, requireCashCurrency(widget.paymentCurrency, widget.currencies))}',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ],
              const SizedBox(height: 12),
              Text('${t.tr('displayCurrency')}: ${widget.paymentCurrency}'),
              const SizedBox(height: 12),
              TextField(
                controller: _amount,
                autofocus: true,
                selectAllOnFocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText:
                      '${t.tr('amountPaid')} (${widget.paymentCurrency})',
                  errorText: review.error,
                  errorMaxLines: 4,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.tr('cancel')),
        ),
        FilledButton(
          onPressed: review.result == null ? null : _confirm,
          child: Text(t.tr('confirm')),
        ),
      ],
    );
  }
}
