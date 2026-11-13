// Arabic/English receipt layout. The pdf package reverses Latin letters it
// lays out right-to-left ("(LBP)" printed as ")PBL(", "Orange Juice" as
// "eciuJ egnarO") and only shapes Arabic laid out right-to-left, so every
// printed string is split into script runs, each drawn in its own
// direction. These tests pin the splitting, and that every printout still
// builds with mixed-script content in both languages.
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/print_service.dart';
import 'package:cave_restaurants/core/services/receipt_settings_service.dart';
import 'package:cave_restaurants/core/utils/script_runs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('splitScriptRuns', () {
    test('an Arabic label followed by a currency code is two runs, code kept intact', () {
      expect(splitScriptRuns('الإجمالي (LBP)'), const [
        ScriptRun('الإجمالي', arabic: true),
        ScriptRun('(LBP)', arabic: false),
      ]);
    });

    test('a pure English product name is a single left-to-right run', () {
      expect(splitScriptRuns('Orange Juice 1L'), const [
        ScriptRun('Orange Juice 1L', arabic: false),
      ]);
    });

    test('an amount with an Arabic symbol splits number from symbol', () {
      expect(splitScriptRuns('270,000 ل.ل'), const [
        ScriptRun('270,000', arabic: false),
        ScriptRun('ل.ل', arabic: true),
      ]);
    });

    test('consecutive words of the same script merge into one run', () {
      expect(splitScriptRuns('جبنة حلوم Halloumi Cheese'), const [
        ScriptRun('جبنة حلوم', arabic: true),
        ScriptRun('Halloumi Cheese', arabic: false),
      ]);
    });

    test('empty text gives no runs', () {
      expect(splitScriptRuns(''), isEmpty);
    });
  });

  group('receipt builds with mixed-script content in both languages', () {
    const shop = ShopProfile(
      name: 'سوبرماركت الكهف Cave',
      baseCurrency: 'LBP',
      phone: '+961 70 123 456',
      address: 'بيروت - الحمرا',
    );
    const sale = OrderEntity(
      id: 1, receiptNumber: 'R-1', userId: 1, subtotal: 179000,
      discountAmount: 0, taxAmount: 0, totalAmount: 179000,
      paidAmount: 179000, dueAmount: 0, currencyCode: 'LBP',
      exchangeRate: 1, paymentMethod: 'mixed', status: 'completed',
      createdAt: '2026-09-23T18:40:00',
    );
    const items = [
      OrderItemEntity(id: 1, orderId: 1, productId: 1, productName: 'Pepsi بيبسي', qty: 2, unitPrice: 89500, discount: 0, lineTotal: 179000),
    ];

    for (final rtl in [false, true]) {
      test('receipt (${rtl ? 'Arabic' : 'English'})', () async {
        final bytes = await PrintService().receiptPdfBytes(
          sale: sale,
          items: items,
          shop: shop,
          tenders: const [
            OrderTenderEntity(id: 1, orderId: 1, kind: 'tender', currencyCode: 'USD', amount: 2, amountInBase: 179000),
          ],
          customerName: 'علي Ali',
          receiptSettings: const ReceiptSettings(),
          receiptTexts: ReceiptTexts(isRtl: rtl),
        );
        expect(bytes.length, greaterThan(1000));
      });
    }
  });

  group('pdfVisualPieces', () {
    test('each Arabic word is its own piece, right to left', () {
      expect(pdfVisualPieces('متجر الزاوية'), const [
        ScriptRun('الزاوية', arabic: true),
        ScriptRun('متجر', arabic: true),
      ]);
    });

    test('English inside Arabic keeps its own order', () {
      expect(pdfVisualPieces('الخطة Pro 2'), const [
        ScriptRun('Pro 2', arabic: false),
        ScriptRun('الخطة', arabic: true),
      ]);
    });

    test('vowel marks are left out of printed text', () {
      expect(pdfVisualPieces('شكراً'), const [
        ScriptRun('شكرا', arabic: true),
      ]);
    });
  });
}
