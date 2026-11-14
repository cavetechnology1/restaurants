/// Normal app sales and returns must not consume ingredients until qualified.
abstract final class RestaurantIngredientsCapability {
  // Dedicated guarded QA entrypoint only; ordinary main rejects either flag.
  static const automaticConsumptionEnabled =
      bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') &&
      bool.fromEnvironment('CAVE_QA_INGREDIENT_ACTIVATION');
}

enum IngredientMeasure {
  mass('g'),
  volume('ml'),
  count('count');

  const IngredientMeasure(this.baseUnit);
  final String baseUnit;
}

enum IngredientUnit {
  gram(IngredientMeasure.mass, 1),
  kilogram(IngredientMeasure.mass, 1000),
  millilitre(IngredientMeasure.volume, 1),
  litre(IngredientMeasure.volume, 1000),
  count(IngredientMeasure.count, 1);

  const IngredientUnit(this.measure, this.multiplier);
  final IngredientMeasure measure;
  final int multiplier;
}

/// Signed millionths of g, ml, or count. Only decimal strings are accepted.
/// Bounded below JavaScript's exact-integer ceiling for portable arithmetic.
class IngredientQuantity {
  const IngredientQuantity._(this.measure, this.microUnits);
  static const scale = 1000000;
  static const maxMicroUnits = 9000000000000000;
  final IngredientMeasure measure;
  final int microUnits;

  factory IngredientQuantity.parse(String amount, IngredientUnit unit) {
    final match = RegExp(
      r'^(-?)([0-9]{1,16})(?:\.([0-9]{1,6}))?$',
    ).firstMatch(amount);
    if (match == null) {
      throw ArgumentError('Use a decimal with at most six places');
    }
    final whole = BigInt.parse(match[2]!);
    final fraction = BigInt.parse((match[3] ?? '').padRight(6, '0'));
    var value =
        (whole * BigInt.from(scale) + fraction) * BigInt.from(unit.multiplier);
    if (match[1] == '-') value = -value;
    return IngredientQuantity.fromMicroUnits(unit.measure, bounded(value));
  }

  factory IngredientQuantity.fromMicroUnits(
    IngredientMeasure measure,
    int value,
  ) => IngredientQuantity._(measure, bounded(BigInt.from(value)));

  static int bounded(BigInt value) {
    final maximum = BigInt.from(maxMicroUnits);
    if (value > maximum || value < -maximum) {
      throw RangeError('Ingredient quantity is outside the exact range');
    }
    return value.toInt();
  }
}

enum IngredientMovementReason { opening, adjustment, waste, reversal }

class IngredientRecipeLine {
  const IngredientRecipeLine({
    required this.ingredientId,
    required this.quantity,
  });
  final String ingredientId;
  final IngredientQuantity quantity;
}

class IngredientLedgerEntry {
  const IngredientLedgerEntry({
    required this.id,
    required this.ingredientId,
    required this.deltaMicroUnits,
    required this.reason,
    required this.sourceReference,
    required this.idempotencyKey,
    this.reversesEntryId,
  });
  final String id;
  final String ingredientId;
  final int deltaMicroUnits;
  final IngredientMovementReason reason;
  final String sourceReference;
  final String idempotencyKey;
  final String? reversesEntryId;

  factory IngredientLedgerEntry.fromMap(Map<String, Object?> row) =>
      IngredientLedgerEntry(
        id: row['id'] as String,
        ingredientId: row['ingredient_id'] as String,
        deltaMicroUnits: row['delta_micro'] as int,
        reason: IngredientMovementReason.values.byName(row['reason'] as String),
        sourceReference: row['source_reference'] as String,
        idempotencyKey: row['idempotency_key'] as String,
        reversesEntryId: row['reverses_entry_id'] as String?,
      );
}
