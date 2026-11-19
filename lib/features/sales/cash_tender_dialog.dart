import 'package:flutter/material.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/utils/cash_tender.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';
import 'package:cave_restaurants/core/utils/money.dart';

/// What [showCashTenderDialog] hands back once the cashier confirms.
typedef CashTenderResult =
    ({
      double paidAmountInBase,
      List<MoneyLine> tenders,
      List<MoneyLine> change,
    });

/// A cash checkout dialog that supports mixed-currency tender: the cashier
/// can enter money received in more than one currency (e.g. part USD, part
/// LBP) and, if that adds up to more than the total, choose which currency
/// to hand change back in - the exact "took 10 dollars, gave the rest back
/// in Lebanese, or the other way round" scenario. Change is always computed
/// automatically, never typed, so it can never silently short the till or
/// the customer (see calculateTender's isFullyPaid/changeOwedButNotGiven).
Future<CashTenderResult?> showCashTenderDialog({
  required BuildContext context,
  required double totalInBase,
  required String baseCurrency,
  required String defaultCurrency,
  required List<CurrencyEntity> currencies,
  CurrencyEntity? baseCurrencyDefinition,
  void Function(List<MoneyLine> tenders, List<MoneyLine> change)? onPreview,
}) {
  return showDialog<CashTenderResult>(
    context: context,
    builder:
        (ctx) => _CashTenderDialog(
          totalInBase: totalInBase,
          baseCurrency: baseCurrency,
          defaultCurrency: defaultCurrency,
          currencies: currencies,
          baseCurrencyDefinition: baseCurrencyDefinition,
          onPreview: onPreview,
        ),
  );
}

class _TenderRow {
  _TenderRow(String currencyCode, String initialText)
    : currencyCode = ValueNotifier(currencyCode),
      amountCtrl = (TextEditingController(text: initialText)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: initialText.length,
        ));

  final ValueNotifier<String> currencyCode;
  final TextEditingController amountCtrl;

  double? get amount =>
      amountCtrl.text.trim().isEmpty
          ? 0
          : double.tryParse(amountCtrl.text.trim());

  void dispose() {
    currencyCode.dispose();
    amountCtrl.dispose();
  }
}

class _CashTenderDialog extends StatefulWidget {
  const _CashTenderDialog({
    required this.totalInBase,
    required this.baseCurrency,
    required this.defaultCurrency,
    required this.currencies,
    this.baseCurrencyDefinition,
    this.onPreview,
  });

  final double totalInBase;
  final String baseCurrency;
  final String defaultCurrency;
  final List<CurrencyEntity> currencies;

  /// Explicit base context for calculation only; never a physical picker choice.
  final CurrencyEntity? baseCurrencyDefinition;

  /// Told what is being tendered and the change, as the cashier types (the
  /// customer display shows it).
  final void Function(List<MoneyLine> tenders, List<MoneyLine> change)?
  onPreview;

  @override
  State<_CashTenderDialog> createState() => _CashTenderDialogState();
}

class _CashTenderDialogState extends State<_CashTenderDialog> {
  late final List<_TenderRow> _tenderRows;
  late String _changeCurrency;

  @override
  void initState() {
    super.initState();
    final totalInDefault = convertAmount(
      amount: widget.totalInBase,
      fromCode: widget.baseCurrency,
      toCode: widget.defaultCurrency,
      currencies: _calculationCurrencies,
    );
    _tenderRows = [
      _TenderRow(
        widget.defaultCurrency,
        formatAmount(
          totalInDefault,
          currency: currencyByCode(
            _calculationCurrencies,
            widget.defaultCurrency,
          ),
        ),
      ),
    ];
    _changeCurrency = widget.defaultCurrency;
    for (final row in _tenderRows) {
      row.amountCtrl.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    for (final row in _tenderRows) {
      row.dispose();
    }
    super.dispose();
  }

  void _onChanged() => setState(() {});

  // An inactive base still defines the unit of account. Only the caller's exact
  // matching definition can supply that context; active tender choices stay
  // separate and retain all their original uniqueness/precision checks.
  List<CurrencyEntity> get _calculationCurrencies {
    final base = widget.baseCurrencyDefinition;
    if (base == null ||
        base.code != widget.baseCurrency ||
        widget.currencies.any(
          (currency) => currency.code == widget.baseCurrency,
        )) {
      return widget.currencies;
    }
    return [...widget.currencies, base];
  }

  List<MoneyLine> get _tenderLines => [
    for (final row in _tenderRows)
      MoneyLine(currencyCode: row.currencyCode.value, amount: row.amount!),
  ];

  /// The change to hand back in the selected currency, rounded to what
  /// that currency can actually be handed over as — computed once here and
  /// reused for the live
  /// total, the on-screen change line, and the confirmed result, so all
  /// three always agree with each other and with what ends up recorded.
  List<MoneyLine> _changeLines(double changeDueInBase) {
    if (changeDueInBase <= 0) return const [];
    final currency = requireCashCurrency(_changeCurrency, widget.currencies);
    final raw = convertAmountStrict(
      amount: changeDueInBase,
      fromCode: widget.baseCurrency,
      toCode: _changeCurrency,
      currencies: _calculationCurrencies,
    );
    return [
      MoneyLine(
        currencyCode: _changeCurrency,
        amount: MoneyPrecision(currency.decimalPlaces).round(raw),
      ),
    ];
  }

  /// What's still owed, converted into every other active currency - e.g.
  /// a customer who paid $5 of a $10 total should see the remaining $5
  /// quoted in LBP too, in case they want to (or only can) cover the rest
  /// in a different currency. Display-only: nothing here is recorded, the
  /// cashier still enters an actual tender line to collect it.
  List<MoneyLine> _remainingInOtherCurrencies(double remainingDueInBase) {
    if (remainingDueInBase <= 0) return const [];
    return [
      for (final c in widget.currencies)
        if (c.code != widget.baseCurrency)
          MoneyLine(
            currencyCode: c.code,
            amount: convertAmount(
              amount: remainingDueInBase,
              fromCode: widget.baseCurrency,
              toCode: c.code,
              currencies: _calculationCurrencies,
            ),
          ),
    ];
  }

  String? _rowError(_TenderRow row, AppLocalizations t) {
    late final CurrencyEntity currency;
    try {
      currency = requireCashCurrency(row.currencyCode.value, widget.currencies);
    } on ArgumentError {
      return t.tr('cashTenderCurrencyUnavailable');
    }
    final amount = row.amount;
    if (amount == null || !fitsCashAmount(amount, currency.decimalPlaces)) {
      return t
          .tr('cashTenderAmountInvalid')
          .replaceAll('{currency}', currency.code)
          .replaceAll('{places}', '${currency.decimalPlaces}');
    }
    return null;
  }

  ({TenderCalculation calc, List<MoneyLine> change, double owed}) get _review {
    final tendered = _tenderLines;
    final withoutChange = calculateTender(
      totalDueInBase: widget.totalInBase,
      tenders: tendered,
      change: const [],
      currencies: _calculationCurrencies,
      baseCurrencyCode: widget.baseCurrency,
    );
    final precision = MoneyPrecision(withoutChange.decimalPlaces);
    final difference =
        precision.units(withoutChange.totalTenderedInBase) -
        precision.units(widget.totalInBase);
    final owed = difference > 0 ? precision.value(difference) : 0.0;
    final change = _changeLines(owed);
    final calc = calculateTender(
      totalDueInBase: widget.totalInBase,
      tenders: tendered,
      change: change,
      currencies: _calculationCurrencies,
      baseCurrencyCode: widget.baseCurrency,
    );
    return (calc: calc, change: change, owed: owed);
  }

  bool _changeMismatch(TenderCalculation calc, List<MoneyLine> change) =>
      calc.changeOwedButNotGiven || (change.isNotEmpty && !calc.isFullyPaid);

  void _confirm() {
    final t = AppLocalizations.of(context);
    if (_tenderRows.any((row) => _rowError(row, t) != null)) {
      setState(() {});
      return;
    }
    try {
      // Re-read the current text/selection rather than a captured old preview.
      final reviewed = _review;
      if (_changeMismatch(reviewed.calc, reviewed.change)) return;
      Navigator.pop(context, (
        paidAmountInBase: reviewed.calc.netPaidInBase,
        tenders: _tenderLines,
        change: reviewed.change,
      ));
    } on ArgumentError {
      setState(() {});
    }
  }

  // Presentation avoids duplicate/missing DropdownButton values. Financial
  // validation still requires exactly one original definition for every code.
  List<CurrencyEntity> get _displayCurrencies {
    final seen = <String>{};
    return [
      for (final currency in widget.currencies)
        if (currency.code.trim().isNotEmpty && seen.add(currency.code))
          currency,
    ];
  }

  void _addRow() {
    final used = _tenderRows.map((r) => r.currencyCode.value).toSet();
    final next =
        _displayCurrencies.where((c) => !used.contains(c.code)).firstOrNull;
    if (next == null) return;
    setState(() {
      final row = _TenderRow(next.code, '');
      row.amountCtrl.addListener(_onChanged);
      _tenderRows.add(row);
    });
  }

  void _removeRow(_TenderRow row) {
    setState(() {
      _tenderRows.remove(row);
      row.dispose();
    });
  }

  String _fmt(double amount, String code) => formatMoney(
    amount,
    currencyByCode(_calculationCurrencies, code),
    code: code,
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final displayCurrencies = _displayCurrencies;
    final displayCodes =
        displayCurrencies.map((currency) => currency.code).toSet();
    final rowErrors = [for (final row in _tenderRows) _rowError(row, t)];
    TenderCalculation? calculation;
    List<MoneyLine> changeLines = const [];
    double changeDueInBase = 0;
    String? reviewError;
    if (rowErrors.every((error) => error == null)) {
      try {
        final reviewed = _review;
        calculation = reviewed.calc;
        changeLines = reviewed.change;
        changeDueInBase = reviewed.owed;
        if (_changeMismatch(reviewed.calc, reviewed.change)) {
          reviewError = t.tr('cashTenderChangeMismatch');
        }
      } on ArgumentError {
        reviewError = t.tr('cashTenderCurrencyUnavailable');
      }
    }
    final calc = calculation;
    final showChange = changeLines.isNotEmpty;
    final canConfirm =
        calc != null &&
        reviewError == null &&
        rowErrors.every((error) => error == null);
    if (widget.onPreview != null && canConfirm) {
      final tenders = _tenderLines;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onPreview!(tenders, changeLines);
      });
    }

    return AlertDialog(
      title: Text(t.tr('completeOrder')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${t.tr('total')}: ${_fmt(widget.totalInBase, widget.baseCurrency)}',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 14),
              Text(
                t.tr('amountTendered'),
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
              for (final row in _tenderRows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: row.amountCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            errorText: _rowError(row, t),
                            errorMaxLines: 3,
                          ),
                          selectAllOnFocus: true,
                          autofocus: row == _tenderRows.first,
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder<String>(
                        valueListenable: row.currencyCode,
                        builder:
                            (_, value, __) => DropdownButton<String>(
                              value:
                                  displayCodes.contains(value) ? value : null,
                              hint: Text(t.tr('currency')),
                              underline: const SizedBox.shrink(),
                              items: [
                                for (final c in displayCurrencies)
                                  DropdownMenuItem(
                                    value: c.code,
                                    child: Text(c.code),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  row.currencyCode.value = v;
                                  setState(() {});
                                }
                              },
                            ),
                      ),
                      if (_tenderRows.length > 1)
                        IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => _removeRow(row),
                        ),
                    ],
                  ),
                ),
              if (displayCurrencies.length > 1 &&
                  _tenderRows.length < displayCurrencies.length)
                TextButton.icon(
                  onPressed: _addRow,
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(t.tr('addAnotherCurrency')),
                ),
              const SizedBox(height: 10),
              if (reviewError != null) ...[
                Text(reviewError, style: TextStyle(color: cs.error)),
                const SizedBox(height: 8),
              ],
              if (calc != null && showChange) ...[
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${t.tr('changeDue')}: '
                        '${_fmt(changeDueInBase, widget.baseCurrency)}',
                        style: Theme.of(
                          context,
                        ).textTheme.titleMedium?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(t.tr('giveChangeIn')),
                    DropdownButton<String>(
                      value:
                          displayCodes.contains(_changeCurrency)
                              ? _changeCurrency
                              : null,
                      hint: Text(t.tr('currency')),
                      underline: const SizedBox.shrink(),
                      items: [
                        for (final c in displayCurrencies)
                          DropdownMenuItem(value: c.code, child: Text(c.code)),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _changeCurrency = v);
                      },
                    ),
                    Text(
                      _fmt(changeLines.first.amount, _changeCurrency),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ] else if (calc != null &&
                  !calc.isFullyPaid &&
                  calc.totalTenderedInBase > 0) ...[
                const SizedBox(height: 4),
                Text(
                  t
                      .tr('stillDueAfterTender')
                      .replaceAll(
                        '{amount}',
                        _fmt(calc.remainingDueInBase, widget.baseCurrency),
                      ),
                  style: TextStyle(color: cs.error, fontSize: 12.5),
                ),
                for (final line in _remainingInOtherCurrencies(
                  calc.remainingDueInBase,
                ))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '≈ ${_fmt(line.amount, line.currencyCode)}',
                      style: TextStyle(
                        color: cs.error.withValues(alpha: 0.75),
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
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
          onPressed: canConfirm ? _confirm : null,
          child: Text(t.tr('confirm')),
        ),
      ],
    );
  }
}
