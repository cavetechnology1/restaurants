import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/restaurant/table_session.dart';

const product = ProductEntity(
  id: 1,
  name: 'Tea',
  sku: 'tea',
  barcode: '',
  costPrice: 1,
  sellPrice: 2,
  stockQty: 10,
  lowStockThreshold: 1,
  currencyCode: 'USD',
);
const rest = CartItem(
  product: product,
  qty: 2,
  unitPrice: 2,
  discount: .4,
  note: 'No sugar',
);
const paying = CartItem(
  product: product,
  qty: 1,
  unitPrice: 2,
  discount: .2,
  note: 'No sugar',
);

class SessionRoute extends ConsumerWidget {
  const SessionRoute({super.key, required this.first});
  final bool first;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Column(
      children: [
        Text(first ? 'First' : 'Reopened'),
        Text('remaining:${ref.watch(tableSplitRestProvider)?.single.qty}'),
        Text('conflict:${ref.watch(tableConflictProvider)}'),
        TextButton(
          onPressed: ref.watch(tableCheckoutBusyProvider) ? null : () {},
          child: const Text('Edit'),
        ),
        TextButton(
          onPressed: () {
            ref.read(tableSplitRestProvider.notifier).state = const [rest];
            ref.read(tableConflictProvider.notifier).state = true;
            Navigator.pushReplacement(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const SessionRoute(first: false),
              ),
            );
          },
          child: const Text('Navigate'),
        ),
      ],
    ),
  );
}

void main() {
  test(
    'whole unpaid bill preserves split quantity discount price and note',
    () {
      final bill = wholeTableBill(const [paying], const [rest]);
      expect(bill.single.qty, 3);
      expect(bill.single.discount, closeTo(.6, 1e-9));
      expect(bill.single.unitPrice, 2);
      expect(bill.single.note, 'No sugar');
      expect(() => bill.add(paying), throwsUnsupportedError);
    },
  );
  test('different split prices and notes remain separate lines', () {
    final changed = paying.copyWith(unitPrice: 3, note: 'With lemon');
    final bill = wholeTableBill([changed], const [rest]);
    expect(bill.length, 2);
    expect(bill.first.unitPrice, 2);
    expect(bill.first.note, 'No sugar');
    expect(bill.last.unitPrice, 3);
    expect(bill.last.note, 'With lemon');
    expect(bill.fold<double>(0, (sum, i) => sum + i.qty), 3);
  });
  testWidgets('checkout lease blocks editing after old route disposal', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(tableCheckoutBusyProvider.notifier).state = true;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SessionRoute(first: true)),
      ),
    );
    await tester.tap(find.text('Navigate'));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsNothing);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Edit'))
          .onPressed,
      isNull,
    );
    container.read(tableCheckoutBusyProvider.notifier).state = false;
    await tester.pump();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Edit'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('real session providers survive route disposal/reopen', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SessionRoute(first: true)),
      ),
    );
    await tester.tap(find.text('Navigate'));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsNothing);
    expect(find.text('Reopened'), findsOneWidget);
    expect(find.text('remaining:2.0'), findsOneWidget);
    expect(find.text('conflict:true'), findsOneWidget);
    final reconstructed = wholeTableBill(const [
      paying,
    ], container.read(tableSplitRestProvider));
    expect(reconstructed.single.qty, 3);
    expect(reconstructed.single.discount, closeTo(.6, 1e-9));
  });
}
