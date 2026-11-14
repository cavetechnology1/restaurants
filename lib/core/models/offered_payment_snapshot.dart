import 'dart:convert';
import 'entities.dart';
import '../utils/currency_utils.dart';
import '../utils/cash_tender.dart';
import '../utils/money.dart';

/// Immutable evidence of the offer, never current settings or a payment request.
class OfferedPaymentSnapshot {
  OfferedPaymentSnapshot({
    required this.baseCurrency,
    required this.displayCurrency,
    required this.method,
    required this.totalBase,
    required List<CurrencyEntity> currencies,
    this.whishPhone,
    this.whishQrBase64,
  }) : currencies = List.unmodifiable(
         [...currencies]..sort((a, b) => a.code.compareTo(b.code)),
       ) {
    if (!['cash', 'card', 'due', 'whish'].contains(method) ||
        currencies.isEmpty ||
        currencies.length > 64 ||
        currencies.map((c) => c.code).toSet().length != currencies.length ||
        currencies.any(
          (c) =>
              c.code.isEmpty ||
              c.code.length > 16 ||
              !c.rateToBase.isFinite ||
              c.rateToBase <= 0 ||
              c.decimalPlaces < 0 ||
              c.decimalPlaces > 4,
        ) ||
        currencyByCode(currencies, baseCurrency) == null ||
        currencyByCode(currencies, displayCurrency) == null ||
        !totalBase.isFinite ||
        totalBase < 0) {
      throw ArgumentError('Invalid offered currency snapshot');
    }
    MoneyPrecision(base.decimalPlaces).units(totalBase);
    for (final c in this.currencies) {
      final offered = convertAmountStrict(
        amount: totalBase,
        fromCode: baseCurrency,
        toCode: c.code,
        currencies: this.currencies,
      );
      if (!offered.isFinite || offered < 0) {
        throw ArgumentError('Unrepresentable offered currency');
      }
      MoneyPrecision(c.decimalPlaces).units(offered);
    }
    if (whishPhone != null && whishPhone!.length > 256) {
      throw ArgumentError('Invalid recipient');
    }
    if (whishQrBase64 != null &&
        (whishQrBase64!.length > 2800000 ||
            base64Decode(whishQrBase64!).length > 2 * 1024 * 1024)) {
      throw ArgumentError('Recipient QR too large');
    }
    if (method == 'whish' &&
        (whishPhone?.trim().isEmpty ?? true) &&
        (whishQrBase64?.isEmpty ?? true)) {
      throw ArgumentError('Whish recipient required');
    }
    if (method != 'whish' && (whishPhone != null || whishQrBase64 != null)) {
      throw ArgumentError('Unexpected recipient');
    }
  }
  final String baseCurrency, displayCurrency, method;
  final double totalBase;
  final List<CurrencyEntity> currencies;
  final String? whishPhone, whishQrBase64;
  CurrencyEntity get base => currencyByCode(currencies, baseCurrency)!;
  double get offeredTotal => convertAmountStrict(
    amount: totalBase,
    fromCode: baseCurrency,
    toCode: displayCurrency,
    currencies: currencies,
  );
  Map<String, dynamic> toJson() => {
    'version': 1,
    'baseCurrency': baseCurrency,
    'displayCurrency': displayCurrency,
    'method': method,
    'totalBase': totalBase,
    'currencies': [for (final c in currencies) c.toMap()],
    if (whishPhone != null) 'whishPhone': whishPhone,
    if (whishQrBase64 != null) 'whishQrBase64': whishQrBase64,
  };
  factory OfferedPaymentSnapshot.fromJson(Map<String, dynamic> m) {
    if (m['version'] != 1) throw ArgumentError('Unsupported offer snapshot');
    return OfferedPaymentSnapshot(
      baseCurrency: m['baseCurrency'] as String,
      displayCurrency: m['displayCurrency'] as String,
      method: m['method'] as String,
      totalBase: (m['totalBase'] as num).toDouble(),
      currencies: [
        for (final c in m['currencies'] as List)
          CurrencyEntity.fromMap(Map<String, Object?>.from(c as Map)),
      ],
      whishPhone: m['whishPhone'] as String?,
      whishQrBase64: m['whishQrBase64'] as String?,
    );
  }
  void validateContext({
    required String baseCode,
    required int places,
    required double total,
    required String paymentMethod,
  }) {
    if (baseCode != baseCurrency ||
        places != base.decimalPlaces ||
        total != totalBase ||
        (paymentMethod != method &&
            !(method == 'cash' && paymentMethod == 'mixed'))) {
      throw ArgumentError('Offer context changed');
    }
  }

  double settlementPaid(List<OrderTenderEntity> rows) {
    final double paid;
    if (method == 'due') {
      paid = 0;
    } else if (method == 'whish') {
      paid = totalBase;
    } else if (method == 'card') {
      if (rows.length != 1) {
        throw ArgumentError('One observed card row required');
      }
      paid = MoneyPrecision(base.decimalPlaces).round(rows.single.amountInBase);
    } else {
      paid =
          calculateTender(
            totalDueInBase: totalBase,
            tenders: [
              for (final r in rows)
                if (r.kind == 'tender')
                  MoneyLine(currencyCode: r.currencyCode, amount: r.amount),
            ],
            change: [
              for (final r in rows)
                if (r.kind == 'change')
                  MoneyLine(currencyCode: r.currencyCode, amount: r.amount),
            ],
            currencies: currencies,
            baseCurrencyCode: baseCurrency,
          ).netPaidInBase;
    }
    validateSettlement(rows, paid);
    return paid;
  }

  void validateSettlement(List<OrderTenderEntity> rows, double paid) {
    final precision = MoneyPrecision(base.decimalPlaces);
    if (!paid.isFinite || paid < 0) {
      throw ArgumentError('Invalid observed payment');
    }
    precision.units(paid);
    if (method == 'due') {
      if (rows.isNotEmpty || paid != 0) {
        throw ArgumentError('Due has no tender');
      }
      return;
    }
    if (rows.isEmpty) throw ArgumentError('Explicit observed tender required');
    for (final r in rows) {
      final c = currencyByCode(currencies, r.currencyCode);
      if (c == null ||
          !['tender', 'change'].contains(r.kind) ||
          !r.amount.isFinite ||
          r.amount < 0 ||
          !r.amountInBase.isFinite) {
        throw ArgumentError('Invalid original tender');
      }
      final cp = MoneyPrecision(c.decimalPlaces);
      if (cp.value(cp.units(r.amount)) != r.amount ||
          convertAmountStrict(
                amount: r.amount,
                fromCode: r.currencyCode,
                toCode: baseCurrency,
                currencies: currencies,
              ) !=
              r.amountInBase) {
        throw ArgumentError('Original tender/rate mismatch');
      }
      precision.units(r.amountInBase);
    }
    final tenders = [
      for (final r in rows)
        if (r.kind == 'tender')
          MoneyLine(currencyCode: r.currencyCode, amount: r.amount),
    ];
    final change = [
      for (final r in rows)
        if (r.kind == 'change')
          MoneyLine(currencyCode: r.currencyCode, amount: r.amount),
    ];
    if (method == 'cash') {
      final calculation = calculateTender(
        totalDueInBase: totalBase,
        tenders: tenders,
        change: change,
        currencies: currencies,
        baseCurrencyCode: baseCurrency,
      );
      if (!calculation.isFullyPaid || calculation.netPaidInBase != paid) {
        throw ArgumentError('Original cash settlement mismatch');
      }
    } else {
      if (rows.length != 1 ||
          rows.single.kind != 'tender' ||
          rows.single.currencyCode != displayCurrency) {
        throw ArgumentError('Original external tender required');
      }
      if (method == 'whish') {
        final display = currencyByCode(currencies, displayCurrency)!;
        if (rows.single.amount !=
                double.parse(
                  offeredTotal.toStringAsFixed(display.decimalPlaces),
                ) ||
            paid != totalBase) {
          throw ArgumentError('Whish full offer required');
        }
      } else if (precision.units(paid) !=
          precision.units(rows.single.amountInBase)) {
        throw ArgumentError('Original card amount mismatch');
      }
    }
  }
}
