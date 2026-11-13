/// Profit report math - same rules as the web (src/features/reports/profit.js):
/// sales are line totals minus order-wide discounts (tax isn't income);
/// cost is the cost saved at sale time, or the product's cost today; profit
/// only counts lines whose cost is known; refunded sales don't count.
library;

class ProfitLine {
  const ProfitLine({
    required this.orderId,
    required this.productKey,
    required this.productName,
    this.categoryKey = 'none',
    required this.day,
    required this.qty,
    required this.lineTotal,
    required this.unitCost,
    this.costAmount,
  });
  final int orderId;
  final String productKey;
  final String productName;
  final String categoryKey;
  final String day; // yyyy-MM-dd
  final double qty;
  final double lineTotal;
  final double? costAmount;
  final double unitCost; // 0 = unknown
}

class ProfitRow {
  ProfitRow(this.key, this.name);
  final String key;
  final String name;
  double qty = 0;
  double sales = 0;
  double cost = 0;
  double profit = 0;
  double unknownSales = 0;

  double get knownSales => sales - unknownSales;
  double? get margin => knownSales > 0 ? profit / knownSales : null;
}

class ProfitReport {
  ProfitReport();
  double sales = 0;
  double cost = 0;
  double profit = 0;
  double unknownSales = 0;
  double discounts = 0;

  /// Dine-in service charges: income with no cost (in sales and profit).
  double serviceCharges = 0;
  double deliveryFees = 0;
  int orders = 0;
  final byProduct = <ProfitRow>[];
  final byCategory = <ProfitRow>[];
  final byDay = <ProfitRow>[];

  double get knownSales => sales - unknownSales;
  double? get margin => knownSales > 0 ? profit / knownSales : null;
}

/// [discountByOrder]: each order's order-wide discount.
ProfitReport computeProfit(
  List<ProfitLine> lines,
  Map<int, double> discountByOrder, {
  Map<int, double> serviceChargeByOrder = const {},
  Map<int, double> deliveryFeeByOrder = const {},
}) {
  final r = ProfitReport();
  final lineSums = <int, double>{};
  for (final l in lines) {
    lineSums[l.orderId] = (lineSums[l.orderId] ?? 0) + l.lineTotal;
  }
  r.orders = lineSums.length;
  final keep = <int, double>{};
  lineSums.forEach((id, sum) {
    final d =
        sum <= 0 ? 0.0 : (discountByOrder[id] ?? 0).clamp(0, sum).toDouble();
    r.discounts += d;
    keep[id] = sum > 0 ? (sum - d) / sum : 1;
  });

  final products = <String, ProfitRow>{};
  final categories = <String, ProfitRow>{};
  final days = <String, ProfitRow>{};
  void bump(
    Map<String, ProfitRow> m,
    String key,
    String name,
    double sales,
    double cost,
    bool known,
    double qty,
  ) {
    final row = m.putIfAbsent(key, () => ProfitRow(key, name));
    row.sales += sales;
    row.qty += qty;
    if (known) {
      row.cost += cost;
      row.profit += sales - cost;
    } else {
      row.unknownSales += sales;
    }
  }

  for (final l in lines) {
    final sales = l.lineTotal * (keep[l.orderId] ?? 1);
    final known = l.costAmount != null || l.unitCost > 0;
    final cost = l.costAmount ?? l.unitCost * l.qty;
    r.sales += sales;
    if (known) {
      r.cost += cost;
      r.profit += sales - cost;
    } else {
      r.unknownSales += sales;
    }
    bump(products, l.productKey, l.productName, sales, cost, known, l.qty);
    bump(categories, l.categoryKey, '', sales, cost, known, l.qty);
    bump(days, l.day, l.day, sales, cost, known, l.qty);
  }
  // Service charges: income with no cost, on the order's day.
  final dayOf = <int, String>{for (final l in lines) l.orderId: l.day};
  serviceChargeByOrder.forEach((id, amount) {
    if (amount <= 0 || !lineSums.containsKey(id)) return;
    r.serviceCharges += amount;
    r.sales += amount;
    r.profit += amount;
    final day = dayOf[id];
    if (day != null) bump(days, day, day, amount, 0, true, 0);
  });
  deliveryFeeByOrder.forEach((id, amount) {
    if (amount <= 0 || !lineSums.containsKey(id)) return;
    r.deliveryFees += amount;
    r.sales += amount;
    r.profit += amount;
    final day = dayOf[id];
    if (day != null) bump(days, day, day, amount, 0, true, 0);
  });

  int byProfit(ProfitRow a, ProfitRow b) {
    final c = b.profit.compareTo(a.profit);
    return c != 0 ? c : b.sales.compareTo(a.sales);
  }

  r.byProduct.addAll(products.values.toList()..sort(byProfit));
  r.byCategory.addAll(categories.values.toList()..sort(byProfit));
  r.byDay.addAll(days.values.toList()..sort((a, b) => a.key.compareTo(b.key)));
  return r;
}

/// Restock rules - same as the web (src/features/reports/restock.js).
const defaultLowStock = 5.0;

int suggestedOrder(double stock, double level) {
  final v = (level * 2 - stock).ceil();
  return v < 1 ? 1 : v;
}
