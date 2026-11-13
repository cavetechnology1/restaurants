/// Shop expenses (rent, salaries, bills...) - the same rules as the web
/// (src/features/expenses/expenses.js) and phone apps, checked against
/// test/fixtures/shared_cases.json "expenses".
///
/// - An expense counts in a period when its date is in [from, to).
/// - With a branch picked, only that branch's expenses count; shop-wide
///   expenses (no branch) count only when looking at the whole shop.
/// - Net profit = profit - expenses.
library;

const expenseCategories = [
  'rent',
  'salaries',
  'utilities',
  'supplies',
  'transport',
  'maintenance',
  'marketing',
  'taxes',
  'other',
];

typedef ExpenseLine =
    ({DateTime? date, String? category, double amount, String? branchId});

class ExpenseSummary {
  const ExpenseSummary(this.total, this.count, this.byCategory);

  final double total;
  final int count;

  /// Category -> total, largest first.
  final List<MapEntry<String, double>> byCategory;
}

/// Whether an expense of [branchId] belongs to [branch] ('all', 'none' for
/// shop-wide, or a branch id).
bool expenseInBranch(String? branchId, String branch) => switch (branch) {
  'all' => true,
  'none' => branchId == null || branchId.isEmpty,
  _ => branchId == branch,
};

ExpenseSummary sumExpenses(
  Iterable<ExpenseLine> expenses, {
  DateTime? from,
  DateTime? to,
  String branch = 'all',
}) {
  final byCategory = <String, double>{};
  var total = 0.0;
  var count = 0;
  for (final e in expenses) {
    final date = e.date;
    if (from != null && (date == null || date.isBefore(from))) continue;
    if (to != null && (date == null || !date.isBefore(to))) continue;
    if (!expenseInBranch(e.branchId, branch)) continue;
    total += e.amount;
    count++;
    final key = expenseCategories.contains(e.category) ? e.category! : 'other';
    byCategory[key] = (byCategory[key] ?? 0) + e.amount;
  }
  final sorted =
      byCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return ExpenseSummary(total, count, sorted);
}

double netProfit(double profit, double expensesTotal) => profit - expensesTotal;

/// When a monthly expense first dated [original] is next due as of [now]:
/// the same day of the month (the last day in shorter months), from the
/// month after the original, once that day has come, and once per month
/// ([lastCopiedMonth] is 'YYYY-MM'). Returns that month and day, or null.
/// Same rule as the server's copyRecurringExpenses (used when this
/// computer isn't linked to the cloud).
({String month, DateTime date})? dueMonthlyCopy(
  DateTime original,
  DateTime now, {
  String? lastCopiedMonth,
}) {
  if (now.year * 12 + now.month <= original.year * 12 + original.month) {
    return null;
  }
  final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
  if (lastCopiedMonth != null && lastCopiedMonth.compareTo(month) >= 0) {
    return null;
  }
  final lastDay = DateTime(now.year, now.month + 1, 0).day;
  final day = original.day < lastDay ? original.day : lastDay;
  if (now.day < day) return null;
  return (month: month, date: DateTime(now.year, now.month, day, 12));
}
