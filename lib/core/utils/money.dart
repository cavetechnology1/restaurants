/// A currency snapshot uses at most four fractional digits. Convert to integer
/// minor units at persistence/settlement boundaries, not only when displaying it.
class MoneyPrecision {
  MoneyPrecision(int decimalPlaces) : places = decimalPlaces.clamp(0, 4);
  final int places;
  int get factor => [1, 10, 100, 1000, 10000][places];

  int units(double amount) {
    if (!amount.isFinite || amount.abs() * factor > 9007199254740991) {
      throw ArgumentError('Invalid monetary amount');
    }
    // The shortest decimal representation preserves operator-entered decimal
    // ties (1.005 USD -> 1.01), unlike a binary-double multiplication alone.
    final decimal = _decimal(amount);
    return _rounded(decimal.coefficient, places + decimal.exponent).toInt();
  }

  /// Compute a percentage from the original decimal inputs, then round once.
  /// Multiplying doubles first can move a tie below its boundary (for example
  /// 1.005 * 10 / 100 becomes 0.10049999999999999 instead of 0.1005).
  double percentage(double amount, double percent) {
    if (!amount.isFinite || !percent.isFinite) {
      throw ArgumentError('Invalid monetary percentage');
    }
    final base = _decimal(amount);
    final rate = _decimal(percent);
    final rounded = _rounded(
      base.coefficient * rate.coefficient,
      places + base.exponent + rate.exponent - 2,
    );
    if (rounded.abs() > BigInt.from(9007199254740991)) {
      throw ArgumentError('Invalid monetary amount');
    }
    return value(rounded.toInt());
  }

  /// The percentage already included in an amount: amount * rate / (100 +
  /// rate). Keep the ratio decimal-exact until the final minor-unit rounding.
  double includedPercentage(double amount, double percent) {
    if (!amount.isFinite || !percent.isFinite || percent < 0) {
      throw ArgumentError('Invalid monetary percentage');
    }
    final base = _decimal(amount);
    final rate = _decimal(percent);
    final exponent = rate.exponent < 0 ? rate.exponent : 0;
    final ten = BigInt.from(10);
    final rateUnits = rate.coefficient * ten.pow(rate.exponent - exponent);
    var numerator = base.coefficient * rateUnits;
    var denominator = BigInt.from(100) * ten.pow(-exponent) + rateUnits;
    final shift = places + base.exponent;
    if (shift >= 0) {
      numerator *= ten.pow(shift);
    } else {
      denominator *= ten.pow(-shift);
    }
    final rounded =
        (numerator.abs() * BigInt.two + denominator) ~/
        (denominator * BigInt.two);
    if (rounded > BigInt.from(9007199254740991)) {
      throw ArgumentError('Invalid monetary amount');
    }
    return value((numerator.isNegative ? -rounded : rounded).toInt());
  }

  /// Multiply and sum the original decimal inputs, rounding only the total.
  double productSum(Iterable<({double quantity, double price})> lines) {
    final products =
        lines.map((line) {
          if (!line.quantity.isFinite || !line.price.isFinite) {
            throw ArgumentError('Invalid monetary amount');
          }
          final a = _decimal(line.quantity), b = _decimal(line.price);
          return (
            coefficient: a.coefficient * b.coefficient,
            exponent: a.exponent + b.exponent,
          );
        }).toList();
    final exponent = products.fold(
      0,
      (int value, line) => line.exponent < value ? line.exponent : value,
    );
    final total = products.fold(
      BigInt.zero,
      (sum, line) =>
          sum +
          line.coefficient * BigInt.from(10).pow(line.exponent - exponent),
    );
    final rounded = _rounded(total, places + exponent);
    if (rounded.abs() > BigInt.from(9007199254740991)) {
      throw ArgumentError('Invalid monetary amount');
    }
    return value(rounded.toInt());
  }

  static ({BigInt coefficient, int exponent}) _decimal(double amount) {
    final parts = amount.abs().toString().toLowerCase().split('e');
    final mantissa = parts.first;
    final fractional =
        mantissa.contains('.')
            ? mantissa.length - mantissa.indexOf('.') - 1
            : 0;
    final digits = BigInt.parse(mantissa.replaceAll('.', ''));
    return (
      coefficient: amount.isNegative ? -digits : digits,
      exponent: (parts.length == 2 ? int.parse(parts.last) : 0) - fractional,
    );
  }

  static BigInt _rounded(BigInt coefficient, int shift) {
    final ten = BigInt.from(10);
    final digits = coefficient.abs();
    final rounded =
        shift >= 0
            ? digits * ten.pow(shift)
            : (digits + ten.pow(-shift) ~/ BigInt.two) ~/ ten.pow(-shift);
    return coefficient.isNegative ? -rounded : rounded;
  }

  double value(int units) => units / factor;
  double round(double amount) => value(units(amount));
}
