import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/analytics_service.dart';
import 'package:cave_restaurants/core/utils/saved_calendar_date_sql.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Deliberately broad, deterministic raw values; no DateTime normalization.
/// Values are bound, never interpolated into SQL.
List<Object?> _corpus() {
  final values = <Object?>[
    null,
    42,
    1.25,
    Uint8List.fromList([50, 48, 50, 54]),
  ];
  for (final year in [
    '0000',
    '0001',
    '1900',
    '2000',
    '2024',
    '2026',
    '9999',
    '10000',
  ]) {
    for (final month in ['00', '01', '02', '04', '12', '13']) {
      for (final day in ['00', '01', '28', '29', '30', '31', '32']) {
        final date = '$year-$month-$day';
        values.addAll([date, '${date}T23:59:59.123456789+05:45']);
      }
    }
  }
  for (final hour in ['00', '09', '23', '24', '99', '-1']) {
    for (final minute in ['00', '59', '60', '0x']) {
      for (final second in ['00', '59', '60']) {
        values.add('2026-11-18T$hour:$minute:$second');
      }
    }
  }
  for (final tail in [
    '',
    'Z',
    '+00:00',
    '-00:00',
    '+23:59',
    '-03:30',
    '.0',
    '.123456789Z',
    '.123+05:45',
    '.',
    '.Z',
    '.123ZZ',
    '.12.3',
    'z',
    '+24:00',
    '+00:60',
    '+0000',
    '+00',
    'Zjunk',
    '\n',
    '\r',
    ' ',
    '\t',
  ]) {
    values.add('2026-11-18T12:34:56$tail');
    values.add('2026-11-18 12:34:56$tail');
  }
  const base = '2026-11-18T12:34:56.123456789+05:45';
  for (var i = 0; i <= base.length; i++) {
    values.add('${base.substring(0, i)}\u0000${base.substring(i)}');
  }
  final arabicOne = String.fromCharCode(0x0661);
  final fullWidthOne = String.fromCharCode(0xff11);
  values.addAll([
    '',
    'bad-date',
    ' 2026-11-18',
    '2026-11-18 ',
    '2026-11-18\n',
    '2026-11-18Z',
    '2026-11-18T12:34',
    '2026-11-18t12:34:56Z',
    '2026-11-18T12:34:56.\u0000',
    '2026-11-18T12:34:56.$arabicOne',
    '2026-11-18T12:34:56.$fullWidthOne',
    '2026-11-18T12:34:5$arabicOne',
    '2026-11-18T12:34:56+0$arabicOne:00',
    '2026-11-${arabicOne}8',
    '2026-11-${fullWidthOne}8',
    '\uFEFF2026-11-18',
    '2026-11-18T23:30:00Z',
    '2026-11-19T01:30:00+02:00',
    '2026-03-08T02:30:00',
    '2026-11-01T01:30:00',
  ]);
  return values;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previousPaths;
  late int actor;
  final service = AnalyticsService();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('saved-date-native-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    actor = (await AppDatabase.instance.db.query('users')).first['id'] as int;
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  test(
    'native strict grammar equals the real Dart parser including NUL and nonASCII',
    () async {
      final corpus = _corpus();
      var compared = 0;
      for (var start = 0; start < corpus.length; start += 100) {
        final part = corpus.skip(start).take(100).toList();
        final bindings = [
          for (var i = 0; i < part.length; i++) '($i,?)',
        ].join(',');
        final rows = await AppDatabase.instance.db.rawQuery(
          '''WITH saved_date_input(ordinal,raw) AS (VALUES $bindings),
${SavedRecordDateSql.validationCtes}
SELECT ordinal,accepted FROM saved_date_validation ORDER BY ordinal''',
          part,
        );
        expect(rows.length, part.length);
        for (var i = 0; i < part.length; i++) {
          expect(
            rows[i]['accepted'],
            SavedRecordDate.tryParse(part[i]) == null ? 0 : 1,
            reason: 'raw grammar case ${start + i}: ${jsonEncode(part[i])}',
          );
          compared++;
        }
      }
      expect(compared, corpus.length);
      expect(compared, greaterThan(800));
      debugPrintSynchronously('saved_date_sql_equivalence cases=$compared');
    },
  );

  test(
    'raw indexed bounds and old prefix bounds yield the same accepted financial set',
    () async {
      final db = AppDatabase.instance.db;
      final strings = _corpus().whereType<String>().toList();
      await db.transaction((tx) async {
        final batch = tx.batch();
        for (var i = 0; i < strings.length; i++) {
          batch.insert('orders', {
            'receipt_number': 'CORPUS-$i',
            'user_id': actor,
            'subtotal': 1,
            'total_amount': 1,
            'currency_code': 'USD',
            'currency_decimal_places': 2,
            'created_at': strings[i],
          });
        }
        await batch.commit(noResult: true);
      });
      for (final keys in [
        ['2026-11-18', '2026-11-19'],
        ['2026-11-18', '2026-11-20'],
        ['2024-02-01', '2024-03-01'],
        ['0001-01-01', '2000-01-01'],
      ]) {
        Future<Set<int>> accepted(String predicate) async {
          final rows = await db.rawQuery(
            'SELECT e.id,e.created_at FROM pos_financial_entries e WHERE $predicate',
            keys,
          );
          return rows
              .where((r) => SavedRecordDate.tryParse(r['created_at']) != null)
              .map((r) => r['id'] as int)
              .toSet();
        }

        expect(
          await accepted(SavedRecordDateSql.selectedBounds),
          await accepted(
            'substr(e.created_at,1,10)>=? AND substr(e.created_at,1,10)<?',
          ),
        );
      }
      final plan = await db.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM pos_financial_entries e WHERE ${SavedRecordDateSql.selectedBounds}',
        ['2026-11-18', '2026-11-19'],
      );
      final details = plan.map((r) => r['detail'].toString()).toList();
      expect(
        details.any(
          (s) => s.contains('idx_orders_date') && s.contains('created_at>'),
        ),
        isTrue,
        reason:
            'actual financial view must retain the existing orders date index range seek',
      );
      debugPrintSynchronously('saved_date_view_plan ${jsonEncode(details)}');
    },
  );

  test(
    '100k owned history returns one diagnostic scalar and only selected candidate rows',
    () async {
      final db = AppDatabase.instance.db;
      await db.transaction((tx) async {
        await tx.rawInsert(
          '''
WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<100000)
INSERT INTO orders(receipt_number,user_id,subtotal,total_amount,paid_amount,currency_code,currency_decimal_places,created_at)
SELECT 'HISTORY-'||n,?,1,1,1,'USD',2,
  CASE WHEN n%1000=0 THEN 'bad-date' ELSE '2020-01-01 12:00:00' END FROM seq''',
          [actor],
        );
        await tx.rawInsert(
          '''
INSERT INTO sale_returns(id,fingerprint,order_id,actor_id,actor_name,reason,method,currency_code,decimal_places,amount,tax_amount,discount_amount,subtotal,service_charge,created_at)
SELECT 'HISTORY-RETURN-'||id,'HISTORY-RETURN-'||id,id,?,'Synthetic','Synthetic','cash','USD',2,1,0,0,1,0,
  CASE WHEN id%100=0 THEN '2020-02-30' ELSE '2020-01-02T12:00:00' END
FROM orders WHERE id<=1000''',
          [actor],
        );
      });
      Future<int> add(
        String receipt,
        String code,
        int precision,
        double amount,
        String date,
      ) => db.insert('orders', {
        'receipt_number': receipt,
        'user_id': actor,
        'subtotal': amount,
        'total_amount': amount,
        'paid_amount': amount,
        'currency_code': code,
        'currency_decimal_places': precision,
        'created_at': date,
      });
      final jod = await add(
        'SELECTED-JOD',
        'JOD',
        3,
        1.001,
        '2026-11-18T00:00:00Z',
      );
      await add('SELECTED-USD', 'USD', 2, 10.25, '2026-11-18 12:00:00');
      await add(
        'SELECTED-FRACTION',
        'JOD',
        3,
        .001,
        '2026-11-18T23:59:59.999999999+05:45',
      );
      await add('SELECTED-INVALID', 'USD', 2, 256, '2026-11-18T24:00:00');
      await db.insert('sale_returns', {
        'id': 'SELECTED-RETURN',
        'fingerprint': 'SELECTED-RETURN',
        'order_id': jod,
        'actor_id': actor,
        'actor_name': 'Synthetic',
        'reason': 'Synthetic',
        'method': 'cash',
        'currency_code': 'JOD',
        'decimal_places': 3,
        'amount': .001,
        'tax_amount': 0,
        'discount_amount': 0,
        'subtotal': .001,
        'service_charge': 0,
        'created_at': '2026-11-18T23:59:59.999999999',
      });
      final count =
          (await db.rawQuery(
            'SELECT COUNT(*) n FROM pos_financial_entries',
          )).single['n'];
      expect(count, 101005);
      final changes =
          (await db.rawQuery('SELECT total_changes() n')).single['n'];
      final clock = Stopwatch()..start();
      var pulses = 0, lastPulse = 0, maxGapMicros = 0;
      final pulse = Timer.periodic(const Duration(milliseconds: 1), (_) {
        final now = clock.elapsedMicroseconds;
        final gap = now - lastPulse;
        if (gap > maxGapMicros) maxGapMicros = gap;
        lastPulse = now;
        pulses++;
      });
      late RecordedSavedDatePeriod result;
      try {
        result = await service.recordedSavedDatePeriod(
          SavedDateRange.fromDateTimes(
            DateTime(2026, 11, 18),
            DateTime(2026, 11, 18),
          ),
        );
      } finally {
        pulse.cancel();
        clock.stop();
      }
      final scalar = await db.rawQuery(SavedRecordDateSql.invalidCountQuery);
      final candidates = await db.rawQuery(
        'SELECT e.id,e.created_at FROM pos_financial_entries e WHERE ${SavedRecordDateSql.selectedBounds}',
        ['2026-11-18', '2026-11-19'],
      );
      expect(scalar, hasLength(1));
      expect(scalar.single.keys.toList(), ['n']);
      expect(scalar.single['n'], 111);
      expect(candidates, hasLength(5));
      expect(result.period.undatedEntryCount, 111);
      expect(result.period.entryCount, 4);
      expect(result.period.saleCount, 3);
      expect(result.period.returnCount, 1);
      expect(result.period.currencies.map((c) => c.revenue), [
        '1.001',
        '10.25',
      ]);
      expect(result.noZoneSuffixEntryCount, 2);
      expect(
        (await db.rawQuery('SELECT total_changes() n')).single['n'],
        changes,
      );
      expect(
        pulses,
        greaterThan(0),
        reason:
            'native worker operation permits UI-isolate event-loop progress',
      );
      debugPrintSynchronously(
        'saved_date_scale ${jsonEncode({'ownedFinancialRows': count, 'nativeDiagnosticResultRows': scalar.length, 'nativeDiagnosticResultCells': scalar.single.length, 'selectedCandidateRows': candidates.length, 'selectedAcceptedRows': result.period.entryCount, 'globalInvalidCount': result.period.undatedEntryCount, 'elapsedMicrosObserved': clock.elapsedMicroseconds, 'eventLoopPulsesObserved': pulses, 'maxPulseGapMicrosObserved': maxGapMicros, 'qualification': 'observed on this host only; no cross-device latency threshold or native memory claim'})}',
      );
    },
  );
}
