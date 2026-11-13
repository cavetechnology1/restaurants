import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_flow.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_service.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_settings.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';

ProductEntity product({
  int id = 1,
  String name = 'Espresso',
  double cost = 0.9,
  double price = 2.5,
  String sku = 'SKU-SECRET-77',
  String barcode = '9990001112223',
  double stock = 41,
  String? image,
  String pricing = 'fixed',
  String? unit,
}) => ProductEntity(
  id: id,
  name: name,
  sku: sku,
  barcode: barcode,
  costPrice: cost,
  sellPrice: price,
  stockQty: stock,
  lowStockThreshold: 3,
  currencyCode: 'USD',
  imagePath: image,
  pricingMethod: pricing,
  unit: unit,
);

String money(double v) => '\$${v.toStringAsFixed(2)}';

void main() {
  group('what the display may carry', () {
    test('a bill never holds cost, stock, SKU or barcode', () {
      final builder = DisplaySnapshotBuilder(money: money);
      final snapshot = builder.selling(
        cart: [
          CartItem(product: product(), qty: 2, unitPrice: 2.5),
          CartItem(
            product: product(id: 2, name: 'Cake', cost: 7.77, price: 12),
            qty: 1,
            unitPrice: 12,
            discount: 1,
          ),
        ],
        subtotal: 16,
        discount: 1,
        tax: 0,
        serviceCharge: 0,
        total: 15,
        customerName: 'Rana Haddad',
      );
      final wire = snapshot.encode();
      for (final secret in const [
        'SKU-SECRET-77',
        '9990001112223',
        '0.9',
        '7.77',
        '41',
        'Rana Haddad', // the name stays off unless the shop turned it on
      ]) {
        expect(wire, isNot(contains(secret)), reason: secret);
      }
      // Every key is on the list of what a message may carry.
      final keys = (jsonDecode(wire) as Map).keys.cast<String>().toSet();
      expect(DisplaySnapshot.allowedKeys, containsAll(keys));
      for (final line in (jsonDecode(wire)['lines'] as List)) {
        expect(
          (line as Map).keys.toSet().difference({
            'name', 'qty', 'unit', 'total', 'image', 'discount', 'note',
          }),
          isEmpty,
        );
      }
    });

    test('the customer name shows only when the shop allows it', () {
      final cart = [CartItem(product: product(), qty: 1, unitPrice: 2.5)];
      DisplaySnapshot make(bool show) => DisplaySnapshotBuilder(
        money: money,
        showCustomerName: show,
      ).selling(
        cart: cart,
        subtotal: 2.5,
        discount: 0,
        tax: 0,
        serviceCharge: 0,
        total: 2.5,
        customerName: '  Rana  ',
      );
      expect(make(false).customerName, isNull);
      expect(make(true).customerName, 'Rana');
    });

    test('the display files never reach the database or the cloud', () {
      // The second window has no database, cloud or login: only what the till
      // sends. Keep its source free of those imports.
      const files = [
        'lib/features/customer_display/display_models.dart',
        'lib/features/customer_display/ui/customer_display_screen.dart',
        'lib/features/customer_display/ui/customer_display_host.dart',
        'lib/features/customer_display/customer_display_window_app.dart',
      ];
      for (final f in files) {
        final source = File(f).readAsStringSync();
        for (final banned in const [
          'app_database',
          'cloud_sync',
          'auth_service',
          'order_service',
          'product_service',
          'core/models/entities',
          'package:sqflite',
        ]) {
          expect(source, isNot(contains(banned)), reason: '$f imports $banned');
        }
      }
    });
  });

  group('snapshots', () {
    test('survive a trip through JSON', () {
      final s = DisplaySnapshot(
        stage: DisplayStage.paying,
        lines: const [
          DisplayLine(
            name: 'Cake',
            qtyText: '1',
            unitText: r'$12.00',
            totalText: r'$11.00',
            discountText: r'-$1.00',
            note: 'No nuts',
            imagePath: '/tmp/cake.jpg',
          ),
        ],
        changedIndex: 0,
        itemCount: 1,
        subtotalText: r'$12.00',
        totalText: r'$11.00',
        payment: DisplayPayment.cash,
        tenderedText: r'$20.00',
        changeText: r'$9.00',
        receiptNumber: 'R1',
        reviewUrl: 'https://disabled.invalid',
      );
      final back = DisplaySnapshot.fromJson(
        Map<String, dynamic>.from(jsonDecode(s.encode()) as Map),
      );
      expect(back, s);
      expect(back.lines.single.note, 'No nuts');
      expect(back.payment, DisplayPayment.cash);
    });

    test('an unknown or empty message is the welcome screen', () {
      expect(DisplaySnapshot.fromJson({}).stage, DisplayStage.idle);
      expect(DisplaySnapshot.fromJson({'stage': 'nope'}).stage, DisplayStage.idle);
    });

    test('config clamps and defaults', () {
      final c = DisplayConfig.fromJson({
        'language': 'fr',
        'theme': 'purple',
        'promoSeconds': 1,
        'thanksSeconds': 999,
      });
      expect(c.language, 'en');
      expect(c.theme, 'light');
      expect(c.promoSeconds, 3);
      expect(c.thanksSeconds, 60);
      expect(
        const DisplayConfig(language: 'ar', shopNameAr: 'متجر', shopName: 'Shop').name,
        'متجر',
      );
      expect(
        const DisplayConfig(language: 'ar', shopName: 'Shop').name,
        'Shop',
      );
    });
  });

  group('lines', () {
    final builder = DisplaySnapshotBuilder(money: money);

    test('quantities read like a person would say them', () {
      expect(DisplaySnapshotBuilder.qtyText(3), '3');
      expect(DisplaySnapshotBuilder.qtyText(0.348, unit: 'kg'), '0.348 kg');
      expect(DisplaySnapshotBuilder.qtyText(1.5), '1.5');
      expect(DisplaySnapshotBuilder.qtyText(2.0, unit: ' kg '), '2 kg');
    });

    test('a weighed item shows its unit, a counted one does not', () {
      final weighed = builder.line(
        CartItem(
          product: product(pricing: 'weight', unit: 'kg'),
          qty: 0.348,
          unitPrice: 9,
        ),
      );
      expect(weighed.qtyText, '0.348 kg');
      final counted = builder.line(
        CartItem(product: product(unit: 'kg'), qty: 2, unitPrice: 2.5),
      );
      expect(counted.qtyText, '2');
    });

    test('discounts and notes show; blank notes do not', () {
      final l = builder.line(
        CartItem(
          product: product(),
          qty: 2,
          unitPrice: 2.5,
          discount: 0.5,
          note: '  ',
        ),
      );
      expect(l.discountText, '-\$0.50');
      expect(l.totalText, '\$4.50');
      expect(l.note, isNull);
    });

    test('the changed line is the added one, or the one whose quantity moved', () {
      final a = CartItem(product: product(id: 1), qty: 1, unitPrice: 1);
      final b = CartItem(product: product(id: 2), qty: 1, unitPrice: 1);
      expect(DisplaySnapshotBuilder.changedIndex([], [a]), 0);
      expect(DisplaySnapshotBuilder.changedIndex([a], [a, b]), 1);
      expect(DisplaySnapshotBuilder.changedIndex([a, b], [a.copyWith(qty: 2), b]), 0);
      expect(DisplaySnapshotBuilder.changedIndex([a, b], [a]), 0);
      expect(DisplaySnapshotBuilder.changedIndex([a], []), isNull);
    });

    test('an empty cart is the welcome screen', () {
      final s = builder.selling(
        cart: const [],
        subtotal: 0,
        discount: 0,
        tax: 0,
        serviceCharge: 0,
        total: 0,
      );
      expect(s.stage, DisplayStage.idle);
    });
  });

  group('the sale flow', () {
    DisplaySnapshot bill(int n) => DisplaySnapshot(
      stage: n == 0 ? DisplayStage.idle : DisplayStage.selling,
      lines: [
        for (var i = 0; i < n; i++)
          const DisplayLine(name: 'x', qtyText: '1', unitText: '1', totalText: '1'),
      ],
      totalText: '1',
    );

    test('a rebuild during payment does not pull the customer back to the bill', () {
      final sent = <DisplayStage>[];
      final flow = CustomerDisplayFlow(publish: (s) => sent.add(s.stage));
      flow.selling(bill(2));
      flow.paying(const DisplaySnapshot(stage: DisplayStage.paying));
      flow.selling(bill(2)); // the till rebuilds while the dialog is open
      expect(sent, [DisplayStage.selling, DisplayStage.paying]);
      flow.cancelPaying(bill(2));
      expect(sent.last, DisplayStage.selling);
    });

    test('the thank-you stays, then the welcome screen returns', () {
      fakeAsync((async) {
        final sent = <DisplayStage>[];
        final flow = CustomerDisplayFlow(
          publish: (s) => sent.add(s.stage),
          thanksFor: const Duration(seconds: 8),
        );
        flow.selling(bill(1));
        flow.paying(const DisplaySnapshot(stage: DisplayStage.paying));
        flow.thanks(const DisplaySnapshot(stage: DisplayStage.thanks));
        flow.selling(bill(0)); // the cart was cleared: ignored
        async.elapse(const Duration(seconds: 7));
        expect(sent.last, DisplayStage.thanks);
        async.elapse(const Duration(seconds: 2));
        expect(sent.last, DisplayStage.idle);
      });
    });

    test('the next customer\'s first item ends the thank-you at once', () {
      fakeAsync((async) {
        final sent = <DisplayStage>[];
        final flow = CustomerDisplayFlow(publish: (s) => sent.add(s.stage));
        flow.thanks(const DisplaySnapshot(stage: DisplayStage.thanks));
        flow.selling(bill(1));
        expect(sent.last, DisplayStage.selling);
        async.elapse(const Duration(seconds: 30));
        expect(sent.last, DisplayStage.selling); // the old timer did not fire
      });
    });
  });

  group('settings', () {
    test('round trip, with safe defaults for a bad file', () {
      const s = CustomerDisplaySettings(
        enabled: true,
        monitorId: '2',
        language: 'ar',
        theme: 'black',
        welcomeAr: 'أهلاً',
        promoImages: ['/a.jpg'],
        tabletEnabled: true,
        tabletCode: '123456',
      );
      expect(
        CustomerDisplaySettings.fromJson(
          Map<String, dynamic>.from(jsonDecode(jsonEncode(s.toJson())) as Map),
        ),
        s,
      );
      final bad = CustomerDisplaySettings.fromJson({
        'language': 'zz',
        'theme': 'zz',
        'tabletPort': 5,
        'promoImages': List.generate(20, (i) => '/p$i.jpg'),
      });
      expect(bad.language, 'follow');
      expect(bad.theme, 'follow');
      expect(bad.tabletPort, 1024);
      expect(bad.promoImages.length, CustomerDisplaySettings.maxPromoImages);
    });

    test('the pairing code is six digits', () {
      for (var i = 0; i < 50; i++) {
        expect(CustomerDisplaySettings.newCode(), matches(RegExp(r'^\d{6}$')));
      }
    });

    test('copyWith can clear the chosen monitor', () {
      const s = CustomerDisplaySettings(monitorId: '3');
      expect(s.copyWith(monitorId: null).monitorId, isNull);
      expect(s.copyWith(enabled: true).monitorId, '3');
    });
  });

  group('monitors', () {
    const primary = MonitorInfo(id: '1', name: 'Built-in', bounds: Rect.fromLTWH(0, 0, 1440, 900), primary: true);
    const other = MonitorInfo(id: '2', name: 'DELL', bounds: Rect.fromLTWH(1440, 0, 1920, 1080), primary: false);
    const third = MonitorInfo(id: '3', name: 'LG', bounds: Rect.fromLTWH(3360, 0, 1920, 1080), primary: false);
    final service = CustomerDisplayService.forTest(monitors: () async => [primary]);

    test('the other monitor is chosen automatically', () {
      expect(service.pickMonitor([primary, other], null)?.id, '2');
    });

    test('the chosen monitor wins, and a missing one falls back', () {
      expect(service.pickMonitor([primary, other, third], '3')?.id, '3');
      expect(service.pickMonitor([primary, other], '3')?.id, '2');
    });

    test('with one monitor there is nowhere to put it', () {
      expect(service.pickMonitor([primary], null), isNull);
    });

    test('switched on with one monitor: waits, opens nothing', () async {
      final s = CustomerDisplayService.forTest(monitors: () async => [primary]);
      await s.apply(
        active: true,
        settings: const CustomerDisplaySettings(enabled: true),
        config: const DisplayConfig(),
      );
      expect(s.status.value, DisplayStatus.noSecondMonitor);
      await s.apply(
        active: false,
        settings: const CustomerDisplaySettings(enabled: true),
        config: const DisplayConfig(),
      );
      expect(s.status.value, DisplayStatus.off);
      await s.shutdown();
    });
  });
}
