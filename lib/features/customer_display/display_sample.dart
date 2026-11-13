import 'package:cave_restaurants/features/customer_display/display_models.dart';

/// A made-up sale, for trying the customer display without ringing one up
/// (the settings page's "Show a sample sale", the tests, the screenshots).
class DisplaySample {
  const DisplaySample._();

  static DisplaySnapshot selling({bool arabic = false, int items = 4}) {
    final all = <DisplayLine>[
      DisplayLine(
        name: arabic ? 'كرواسون بالزبدة' : 'Butter Croissant',
        qtyText: '2',
        unitText: r'$2.50',
        totalText: r'$5.00',
      ),
      DisplayLine(
        name: arabic ? 'كابتشينو' : 'Cappuccino',
        qtyText: '1',
        unitText: r'$3.50',
        totalText: r'$3.50',
      ),
      DisplayLine(
        name: arabic ? 'آيس لاتيه بالكراميل' : 'Caramel Iced Latte',
        qtyText: '1',
        unitText: r'$4.50',
        totalText: r'$4.50',
        note: arabic ? 'بدون سكر' : 'No sugar',
      ),
      DisplayLine(
        name: arabic ? 'سينامون رول' : 'Cinnamon Roll',
        qtyText: '1',
        unitText: r'$3.00',
        totalText: r'$2.00',
        discountText: r'-$1.00',
      ),
      DisplayLine(
        name: arabic ? 'ليمون ونعناع' : 'Lemon & Mint',
        qtyText: '2',
        unitText: r'$3.50',
        totalText: r'$7.00',
      ),
    ];
    final lines = all.take(items.clamp(1, all.length)).toList();
    return DisplaySnapshot(
      stage: DisplayStage.selling,
      lines: lines,
      changedIndex: lines.length - 1,
      itemCount: lines.length + 1,
      subtotalText: r'$22.00',
      discountText: r'-$1.00',
      taxText: r'$1.05',
      totalText: r'$22.05',
    );
  }

  static DisplaySnapshot paying({
    bool arabic = false,
    DisplayPayment payment = DisplayPayment.cash,
  }) => DisplaySnapshot(
    stage: DisplayStage.paying,
    lines: selling(arabic: arabic).lines,
    totalText: r'$22.05',
    payment: payment,
    tenderedText: payment == DisplayPayment.cash ? r'$25.00' : null,
    changeText: payment == DisplayPayment.cash ? r'$2.95' : null,
    whishPhone: payment == DisplayPayment.whish ? '+961 70 123 456' : null,
  );

  static DisplaySnapshot thanks() => const DisplaySnapshot(
    stage: DisplayStage.thanks,
    changeText: r'$2.95',
    receiptNumber: 'INV-2026-00042',
    pointsText: '4/10',
    reviewUrl: 'https://disabled.invalid',
  );
}
