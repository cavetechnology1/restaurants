import '../models/offered_payment_snapshot.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/entities.dart';
import '../utils/cash_tender.dart' show fitsCashAmount;
import '../utils/money.dart';

/// Admission for a new observed payment only. Saved rows and completed exact
/// request replays must return before this current-configuration validation.
abstract final class OrderTenderValidation {
  static Future<void> validate(
    DatabaseExecutor db, {
    required String baseCurrency,
    required int decimalPlaces,
    required double paidAmount,
    required List<OrderTenderEntity> rows,
    required double totalAmount,
    required String paymentMethod,
    OfferedPaymentSnapshot? offeredPayment,
  }) async {
    final profile = await db.query(
      'shop_profile',
      columns: ['base_currency'],
      where: 'id=1',
    );
    if (profile.length != 1 ||
        profile.single['base_currency'] != baseCurrency) {
      throw ArgumentError('Checkout monetary context changed');
    }
    final currencies = await db.query(
      'currencies',
      columns: ['code', 'decimal_places'],
    );
    int placesFor(String code) {
      final matches = currencies.where((row) => row['code'] == code).toList();
      if (matches.length != 1) {
        throw ArgumentError('Unknown tender currency');
      }
      final value = matches.single['decimal_places'];
      if (value is! int || value < 0 || value > 4) {
        throw ArgumentError('Invalid tender currency precision');
      }
      return value;
    }

    int tenderPlacesFor(String code) {
      if (code == baseCurrency) return placesFor(code);
      final offered = offeredPayment?.currencies;
      if (offered == null) return placesFor(code);
      // A prepared offer keeps its original physical-currency grid. Current FX
      // edits or removal must not reinterpret that immutable reviewed input.
      final matches = offered.where((row) => row.code == code).toList();
      if (matches.length != 1 ||
          matches.single.decimalPlaces < 0 ||
          matches.single.decimalPlaces > 4) {
        throw ArgumentError('Unknown offered tender currency precision');
      }
      return matches.single.decimalPlaces;
    }

    final places = placesFor(baseCurrency);
    if (places != decimalPlaces) {
      throw ArgumentError('Checkout monetary context changed');
    }
    if (!fitsCashAmount(paidAmount, places)) {
      throw ArgumentError('Invalid observed paid amount');
    }
    if (offeredPayment != null) {
      offeredPayment.validateContext(
        baseCode: baseCurrency,
        places: places,
        total: totalAmount,
        paymentMethod: paymentMethod,
      );
      offeredPayment.validateSettlement(rows, paidAmount);
    }
    if (rows.isEmpty) return;
    final precision = MoneyPrecision(places);
    var tendered = 0.0, change = 0.0;
    for (final row in rows) {
      if (!{'tender', 'change'}.contains(row.kind) ||
          !fitsCashAmount(row.amount, tenderPlacesFor(row.currencyCode)) ||
          !row.amountInBase.isFinite ||
          row.amountInBase < 0) {
        throw ArgumentError('Invalid observed tender');
      }
      // FX conversion can legitimately contain fractions of a base minor unit.
      // Preserve the raw conversion and the existing aggregate rounding policy.
      precision.units(row.amountInBase);
      if (row.currencyCode == baseCurrency &&
          (!fitsCashAmount(row.amountInBase, places) ||
              precision.units(row.amount) !=
                  precision.units(row.amountInBase))) {
        throw ArgumentError('Base tender amount mismatch');
      }
      if (row.kind == 'tender') {
        tendered += row.amountInBase;
      } else {
        change += row.amountInBase;
      }
    }
    // The existing immutable Whish offer deliberately preserves full quoted
    // base economics after physical foreign-currency rounding. Its exact input,
    // conversion, total and method were revalidated above; this is not provider
    // settlement authority or an exception for unquoted Whish/cash/card rows.
    if (offeredPayment?.method == 'whish') return;
    final net = precision.units(tendered) - precision.units(change);
    if (net < 0 || net != precision.units(paidAmount)) {
      throw ArgumentError('Observed tender net does not match paid amount');
    }
  }
}
