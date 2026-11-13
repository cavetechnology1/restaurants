import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/utils/quick_import.dart';

String? one(String line) => QuickImport.parseLine(line)?.row?.toString();

void main() {
  test('same lines as the web parser', () {
    expect(one('Zaatar manoushe - 1.5'), 'Zaatar manoushe|1.5|USD|');
    expect(one('Cheese 2.5\$'), 'Cheese|2.5|USD|');
    expect(one('\$3 Lahm bi ajeen'), 'Lahm bi ajeen|3.0|USD|');
    expect(one('1. Falafel sandwich ...... 4'), 'Falafel sandwich|4.0|USD|');
    expect(one('7up 1'), '7up|1.0|USD|');
    expect(one('Latte: 4.50 USD'), 'Latte|4.5|USD|');
    expect(one('منقوشة جبنة ٢٫٥\$'), 'منقوشة جبنة|2.5|USD|');
    expect(one('نسكافيه 150,000 ل.ل'), 'نسكافيه|150000.0|USD|');
    expect(one('Water 50000'), 'Water|50000.0|USD|');
    expect(one('Juice 90 000 LBP'), 'Juice|90000.0|USD|');
    expect(QuickImport.parseLine('Drinks:')?.heading, 'Drinks');
    expect(QuickImport.parseLine('مشروبات')?.heading, 'مشروبات');
    expect(QuickImport.parseLine('   '), isNull);
    expect(QuickImport.parseLine('2024'), isNull);
  });

  test('explicit foreign labels are excluded, large prices inherit the configured shop', () {
    final foreign = QuickImport.parseLine('Juice 90000 LBP')!.row!;
    expect(foreign.currencyConflict, isTrue); expect(foreign.include, isFalse);
    for (final code in ['EUR','TMN']) { final row = QuickImport.parseLine('Camera 150000', defaultCurrency: code)!.row!; expect(row.currency, code); expect(row.currencyConflict, isFalse); }
  });

  test('a whole menu, with categories', () {
    final rows = QuickImport.parseList(
      'Manakish\nZaatar - 1.5\nCheese - 2.5\n\nDrinks:\nWater 0.5\nPepsi \$1',
    );
    expect(rows.map((r) => r.toString()), [
      'Zaatar|1.5|USD|Manakish',
      'Cheese|2.5|USD|Manakish',
      'Water|0.5|USD|Drinks',
      'Pepsi|1.0|USD|Drinks',
    ]);
  });
}
