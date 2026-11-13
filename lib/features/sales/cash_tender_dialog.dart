import 'package:flutter/material.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/utils/cash_tender.dart';
import 'package:cave_restaurants/core/utils/currency_utils.dart';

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
          onPreview: onPreview,
        ),
  );
}

class _TenderRow {
  _TenderRow(String currencyCode, String initialText)
    : currencyCode = ValueNotifier(currencyCode),
      amountCtrl = TextEditingController(text: initialText);

  final ValueNotifier<String> currencyCode;
  final TextEditingController amountCtrl;

  double get amount => double.tryParse(amountCtrl.text.trim()) ?? 0;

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
    this.onPreview,
  });

  final double totalInBase;
  final String baseCurrency;
  final String defaultCurrency;
  final List<CurrencyEntity> currencies;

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
      currencies: widget.currencies,
    );
    _tenderRows = [
      _TenderRow(
        widget.defaultCurrency,
        formatAmount(
          totalInDefault,
          currency: currencyByCode(widget.currencies, widget.defaultCurrency),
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

  List<MoneyLine> get _tenderLines => [
    for (final row in _tenderRows)
      MoneyLine(currencyCode: row.currencyCode.value, amount: row.amount),
  ];

  /// The change to hand back in the selected currency, rounded to what
  /// that currency can actually be handed over as (see
  /// roundToCurrencyPlaces) - computed once here and reused for the live
  /// total, the on-screen change line, and the confirmed result, so all
  /// three always agree with each other and with what ends up recorded.
  List<MoneyLine> _changeLines(double changeDueInBase) {
    if (changeDueInBase <= 0.005) return const [];
    final currency = currencyByCode(widget.currencies, _changeCurrency);
    final raw = convertAmount(
      amount: changeDueInBase,
      fromCode: widget.baseCurrency,
      toCode: _changeCurrency,
      currencies: widget.currencies,
    );
    return [
      MoneyLine(
        currencyCode: _changeCurrency,
        amount: roundToCurrencyPlaces(raw, currency),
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
              currencies: widget.currencies,
            ),
          ),
    ];
  }

  TenderCalculation get _calc {
    final tendered = _tenderLines;
    final tenderedInBase = tendered.fold<double>(
      0,
      (sum, l) =>
          sum +
          convertAmount(
            amount: l.amount,
            fromCode: l.currencyCode,
            toCode: widget.baseCurrency,
            currencies: widget.currencies,
          ),
    );
    final changeDueInBase = tenderedInBase - widget.totalInBase;
    return calculateTender(
      totalDueInBase: widget.totalInBase,
      tenders: tendered,
      change: _changeLines(changeDueInBase),
      currencies: widget.currencies,
      baseCurrencyCode: widget.baseCurrency,
    );
  }

  void _addRow() {
    final used = _tenderRows.map((r) => r.currencyCode.value).toSet();
    final next = widget.currencies.firstWhere(
      (c) => !used.contains(c.code),
      orElse: () => widget.currencies.first,
    );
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

  String _fmt(double amount, String code) =>
      formatMoney(amount, currencyByCode(widget.currencies, code), code: code);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final calc = _calc;
    // Matches _changeLines' own threshold exactly - showChange must never
    // be true when _changeLines(calc.totalChangeInBase) would come back
    // empty, or the change Text below would call .first on nothing.
    final changeLines = _changeLines(calc.totalChangeInBase);
    final showChange = changeLines.isNotEmpty;
    if (widget.onPreview != null) {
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
                          decoration: const InputDecoration(isDense: true),
                          autofocus: row == _tenderRows.first,
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder<String>(
                        valueListenable: row.currencyCode,
                        builder:
                            (_, value, __) => DropdownButton<String>(
                              value: value,
                              underline: const SizedBox.shrink(),
                              items: [
                                for (final c in widget.currencies)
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
              if (widget.currencies.length > 1 &&
                  _tenderRows.length < widget.currencies.length)
                TextButton.icon(
                  onPressed: _addRow,
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(t.tr('addAnotherCurrency')),
                ),
              const SizedBox(height: 10),
              if (showChange) ...[
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${t.tr('changeDue')}: '
                        '${_fmt(calc.totalChangeInBase, widget.baseCurrency)}',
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
                      value: _changeCurrency,
                      underline: const SizedBox.shrink(),
                      items: [
                        for (final c in widget.currencies)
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
              ] else if (!calc.isFullyPaid && calc.totalTenderedInBase > 0) ...[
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
          onPressed: () {
            Navigator.pop(context, (
              paidAmountInBase: calc.netPaidInBase,
              tenders: _tenderLines,
              change: changeLines,
            ));
          },
          child: Text(t.tr('confirm')),
        ),
      ],
    );
  }
}
