import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../utils/saved_calendar_date.dart';
import '../utils/saved_calendar_date_sql.dart';

/// Exact candidate population of the existing recorded financial reader.
/// Economic qualification remains in its established Dart guard, not duplicated
/// in SQL. Ambiguous/non-economic historical candidates remain conservatively
/// unavailable evidence rather than being newly classified by date reporting.
abstract final class RecordedFinancialDateSql {
  static const eligibleOrder = '1=1';
  static const eligibleReturn = '1=1';
  static const eligibleExpense = "e.sync_status<>'deleted'";

  static const diagnosticQuery = '''
WITH saved_date_input AS (
 SELECT o.created_at raw,'sale' kind FROM orders o WHERE $eligibleOrder
 UNION ALL SELECT r.created_at raw,'return' kind FROM sale_returns r
 LEFT JOIN orders o ON o.id=r.order_id WHERE $eligibleReturn
 UNION ALL SELECT e.date raw,'expense' kind FROM expenses e WHERE $eligibleExpense
), ${SavedRecordDateSql.validationCtes}
SELECT COALESCE(SUM(CASE WHEN accepted=0 AND kind='sale' THEN 1 ELSE 0 END),0) sales,
 COALESCE(SUM(CASE WHEN accepted=0 AND kind='return' THEN 1 ELSE 0 END),0) returns,
 COALESCE(SUM(CASE WHEN accepted=0 AND kind='expense' THEN 1 ELSE 0 END),0) expenses
FROM saved_date_validation''';

  static const expenseDiagnosticQuery = '''
WITH saved_date_input AS (SELECT e.date raw FROM expenses e WHERE $eligibleExpense),
${SavedRecordDateSql.validationCtes}
SELECT COUNT(*) n FROM saved_date_validation WHERE accepted=0''';

  static String bounds(String field, SavedDateRange? range) =>
      range == null ? '' : ' AND $field>=? AND $field<?';
  static List<Object?> args(SavedDateRange? range) =>
      range == null ? const [] : [range.start.key, range.endExclusive.key];
  static String orderCte(SavedDateRange? range) => '''
WITH saved_date_input AS (SELECT o.id,o.created_at raw FROM orders o
 WHERE $eligibleOrder ${bounds('o.created_at', range)}),
${SavedRecordDateSql.validationCtes}
''';
  static String returnCte(SavedDateRange? range) => '''
WITH saved_date_input AS (SELECT r.id,r.created_at raw FROM sale_returns r
 LEFT JOIN orders o ON o.id=r.order_id WHERE $eligibleReturn ${bounds('r.created_at', range)}),
${SavedRecordDateSql.validationCtes}
''';
  static String expenseQuery(SavedDateRange? range) => '''
WITH saved_date_input AS (SELECT e.id,e.date raw FROM expenses e
 WHERE $eligibleExpense ${bounds('e.date', range)}),
${SavedRecordDateSql.validationCtes}
SELECT e.*,d.saved_offset date_offset FROM expenses e JOIN saved_date_validation d ON d.id=e.id
WHERE d.accepted=1 ORDER BY e.date DESC,e.id DESC''';
}

class RecordedDateSources {
  RecordedDateSources({
    required this.orders,
    required this.localLines,
    required this.returns,
    required this.returnLines,
    required this.expenses,
    required this.unassignedSaleDates,
    required this.unassignedReturnDates,
    required this.unassignedExpenseDates,
  });
  final List<Map<String, Object?>> orders,
      localLines,
      returns,
      returnLines,
      expenses;
  final int unassignedSaleDates, unassignedReturnDates, unassignedExpenseDates;
  int get unassignedDateCount =>
      unassignedSaleDates + unassignedReturnDates + unassignedExpenseDates;
  int get noZoneSuffixCount =>
      [
        ...orders,
        ...returns,
        ...expenses,
      ].where((r) => r['date_offset'] == '').length;
}

/// Caller owns the read transaction. Scalar global diagnostics stay in SQLite;
/// only valid in-range financial records cross into Dart. All-date explicitly
/// requests all valid records, never a guessed date for malformed history.
Future<RecordedDateSources> readRecordedDateSources(
  DatabaseExecutor tx,
  SavedDateRange? range,
) async {
  final diagnostics =
      (await tx.rawQuery(RecordedFinancialDateSql.diagnosticQuery)).single;
  final args = RecordedFinancialDateSql.args(range);
  final orders = await tx.rawQuery(
    '''${RecordedFinancialDateSql.orderCte(range)}
SELECT o.*,substr(o.created_at,1,10) day,d.saved_offset date_offset,
 (SELECT receipt_json FROM cloud_order_state s WHERE s.order_id=o.id LIMIT 1) receipt_json,
 (SELECT COUNT(*) FROM cloud_order_state s WHERE s.order_id=o.id) receipt_state_count
FROM orders o JOIN saved_date_validation d ON d.id=o.id WHERE d.accepted=1''',
    args,
  );
  final localLines = await tx.rawQuery(
    '''${RecordedFinancialDateSql.orderCte(range)}
SELECT i.*,p.cost_price current_cost,p.currency_code current_code,p.category_id
FROM order_items i JOIN orders o ON o.id=i.order_id JOIN saved_date_validation d ON d.id=o.id
LEFT JOIN products p ON p.id=i.product_id WHERE d.accepted=1 AND COALESCE(o.source,'')<>'web' ''',
    args,
  );
  final returns = await tx.rawQuery(
    '''${RecordedFinancialDateSql.returnCte(range)}
SELECT r.*,substr(r.created_at,1,10) day,d.saved_offset date_offset,
 o.status original_status,o.source original_source FROM sale_returns r
JOIN saved_date_validation d ON d.id=r.id LEFT JOIN orders o ON o.id=r.order_id WHERE d.accepted=1''',
    args,
  );
  final returnLines = await tx.rawQuery(
    '''${RecordedFinancialDateSql.returnCte(range)}
SELECT i.*,p.category_id FROM sale_return_items i JOIN saved_date_validation d ON d.id=i.return_id
LEFT JOIN products p ON p.id=i.product_id WHERE d.accepted=1''',
    args,
  );
  final expenses = await tx.rawQuery(
    RecordedFinancialDateSql.expenseQuery(range),
    args,
  );
  return RecordedDateSources(
    orders: orders,
    localLines: localLines,
    returns: returns,
    returnLines: returnLines,
    expenses: expenses,
    unassignedSaleDates: diagnostics['sales'] as int,
    unassignedReturnDates: diagnostics['returns'] as int,
    unassignedExpenseDates: diagnostics['expenses'] as int,
  );
}
