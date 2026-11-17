import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/shared/whatsapp_receipt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

const _missingPrecision =
    'Original receipt precision is unavailable. '
    'Amounts are shown without currency rounding or conversion.';
const _missingPrecisionAr =
    'دقّة الإيصال الأصلية غير متاحة. '
    'تُعرض المبالغ دون تقريب حسب العملة أو تحويلها.';
const _unsafePrecision =
    'The saved receipt precision cannot be safely applied to these amounts. '
    'Amounts are shown without currency rounding or conversion.';

class _Host extends ConsumerWidget {
  const _Host(this.sale, this.items, this.tenders, this.start);
  final OrderEntity sale;
  final List<OrderItemEntity> items;
  final List<OrderTenderEntity> tenders;
  final void Function(Future<void>) start;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ElevatedButton(
    onPressed:
        () => start(
          sendReceiptOnWhatsApp(
            context,
            ref,
            sale: sale,
            items: items,
            tenders: tenders,
            phone: '03 123 456',
          ),
        ),
    child: const Text('draft'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  late Directory root;
  late PathProviderPlatform originalPaths;
  late ProviderContainer container;
  late List<Uri> launches;
  late List<Object> errors;
  late bool complete;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('receipt-financial-qa-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    await AppDatabase.instance.db.update('shop_profile', {
      'name': 'Synthetic historical cafe',
      'base_currency': 'USD',
    }, where: 'id=1');
    await AppDatabase.instance.db.insert('currencies', {
      'code': 'JOD',
      'name': 'Synthetic edited dinar',
      'symbol': 'TODAY-SYMBOL',
      'rate_to_base': 987,
      'decimal_places': 2,
      'symbol_position': 'after',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await PreferencesService().setString(
      'loyalty_settings',
      '{"enabled":true}',
    );
    container = ProviderContainer();
    launches = [];
    errors = [];
    complete = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, (call) async {
          if (call.method != 'launch') {
            throw StateError('Unexpected launch method');
          }
          launches.add(Uri.parse((call.arguments as Map)['url'] as String));
          return true;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, null);
    container.dispose();
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  Future<int> changes() async =>
      (await AppDatabase.instance.db.rawQuery(
            'SELECT total_changes() AS n',
          )).single['n']
          as int;

  Future<String> draft(
    WidgetTester tester, {
    String recordedCode = 'JOD',
    int? recordedPlaces = 3,
    double total = 1.001,
    double paid = 1,
    double due = 0.001,
    double change = 0.002,
    double discount = 0.001,
    double serviceCharge = 0.002,
    double servicePercent = 2,
    double quantity = 1,
    double? lineTotal,
    List<double>? changeComponents,
    bool expectLaunch = true,
    String locale = 'en',
  }) async {
    // Exercise the real local providers and current formatter, not an override
    // which could accidentally implement the desired receipt policy for us.
    await tester.runAsync(() async {
      await container.read(currencyListProvider.future);
      await container.read(shopProfileProvider.future);
    });
    expect(
      container.read(moneyFormatterProvider)(0.001),
      isNot(contains('0.001')),
    );
    final sale = OrderEntity(
      id: 73,
      receiptNumber: 'SYNTHETIC-HISTORICAL',
      userId: 1,
      subtotal: total,
      discountAmount: discount,
      taxAmount: 0,
      serviceCharge: serviceCharge,
      serviceChargePercent: servicePercent,
      totalAmount: total,
      paidAmount: paid,
      dueAmount: due,
      currencyCode: recordedCode,
      currencyDecimalPlaces: recordedPlaces,
      exchangeRate: 123,
      paymentMethod: 'split',
      status: 'due',
      createdAt: '2026-01-01T12:00:00Z',
      source: 'web',
      reviewToken: 'private-synthetic-token',
    );
    final item = OrderItemEntity(
      id: 1,
      orderId: sale.id,
      productId: 1,
      productName: 'Synthetic tea',
      qty: quantity,
      unitPrice: total,
      discount: 0,
      lineTotal: lineTotal ?? total,
    );
    final tenders = [
      for (final amount in changeComponents ?? [change])
        OrderTenderEntity(
          id: 1,
          orderId: sale.id,
          kind: 'change',
          currencyCode: recordedCode,
          amount: amount,
          amountInBase: amount,
        ),
    ];
    final before = await tester.runAsync(changes);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: supportedLocales,
          home: Scaffold(
            body: _Host(sale, [item], tenders, (receipt) {
              receipt.then<void>(
                (_) => complete = true,
                onError: (Object error, StackTrace stack) {
                  errors.add(error);
                  complete = true;
                },
              );
            }),
          ),
        ),
      ),
    );
    await tester.tap(find.text('draft'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(AppLocalizations(Locale(locale)).tr('waReceiptSend')),
    );
    for (var attempt = 0; !complete && attempt < 200; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(complete, isTrue);
    expect(errors, isEmpty);
    expect(
      await tester.runAsync(changes),
      before,
      reason: 'Draft must be read-only',
    );
    expect(tester.takeException(), isNull);
    if (!expectLaunch) {
      expect(launches, isEmpty);
      expect(
        find.text(
          locale == 'ar'
              ? 'يحتوي هذا الإيصال على مبالغ مسجّلة غير صالحة ولا يمكن مشاركته. راجع البيع المحفوظ.'
              : 'This receipt has invalid recorded amounts and cannot be shared. Review the saved sale.',
        ),
        findsOneWidget,
      );
      return '';
    }
    expect(launches, hasLength(1));
    expect(launches.single.path, '/9613123456');
    final text = launches.single.queryParameters['text']!;
    expect(text, isNot(contains('disabled.invalid')));
    expect(text, isNot(contains('private-synthetic-token')));
    expect(text, isNot(contains('TODAY-SYMBOL')));
    return text;
  }

  for (final base in ['USD', 'JOD']) {
    testWidgets(
      'recorded JOD precision wins after current $base settings changed',
      (tester) async {
        await tester.runAsync(
          () => AppDatabase.instance.db.update('shop_profile', {
            'base_currency': base,
          }, where: 'id=1'),
        );
        final text = await draft(tester);
        expect(text, contains('1 × Synthetic tea  JOD 1.001'));
        expect(text, contains('Discount: -JOD 0.001'));
        expect(text, contains('Service charge (2%): JOD 0.002'));
        expect(text, contains('*Total: JOD 1.001*'));
        expect(text, contains('Paid: JOD 1.002 · Change: JOD 0.002'));
        expect(text, contains('Still to pay: JOD 0.001'));
        expect(text, isNot(contains(_missingPrecision)));
        expect(text, isNot(contains('USD')));
      },
    );
  }

  testWidgets(
    'deleted currency row cannot relabel or round a saved JOD receipt',
    (tester) async {
      await tester.runAsync(
        () => AppDatabase.instance.db.delete('currencies', where: "code='JOD'"),
      );
      final text = await draft(tester);
      expect(text, contains('*Total: JOD 1.001*'));
      expect(text, contains('Still to pay: JOD 0.001'));
    },
  );

  testWidgets(
    'recorded USD precision survives today JOD base and edited USD precision',
    (tester) async {
      await tester.runAsync(() async {
        await AppDatabase.instance.db.update('shop_profile', {
          'base_currency': 'JOD',
        }, where: 'id=1');
        await AppDatabase.instance.db.update('currencies', {
          'decimal_places': 3,
        }, where: "code='USD'");
      });
      final text = await draft(
        tester,
        recordedCode: 'USD',
        recordedPlaces: 2,
        total: 1.01,
        due: 0.01,
        change: 0.02,
        discount: 0.01,
        serviceCharge: 0.02,
      );
      expect(text, contains('*Total: USD 1.01*'));
      expect(text, contains('Paid: USD 1.02 · Change: USD 0.02'));
      expect(text, contains('Still to pay: USD 0.01'));
      expect(text, isNot(contains('JOD')));
      expect(text, isNot(contains(_unsafePrecision)));
      expect(text, isNot(contains(_missingPrecision)));
    },
  );

  testWidgets(
    'unknown recorded code stays explicit with its recorded precision',
    (tester) async {
      final text = await draft(tester, recordedCode: 'ZZZ');
      expect(text, contains('*Total: ZZZ 1.001*'));
      expect(text, isNot(contains('USD')));
    },
  );

  for (final places in <int?>[null, -1, 5]) {
    testWidgets(
      'missing or invalid precision $places preserves recorded fractions with warning',
      (tester) async {
        final text = await draft(
          tester,
          recordedPlaces: places,
          total: 1.00001,
          paid: 1,
          due: 0.00001,
          change: 0.00002,
        );
        expect(text, contains('*Total: JOD 1.00001*'));
        expect(text, contains('Paid: JOD 1.00002 · Change: JOD 0.00002'));
        expect(text, contains('Still to pay: JOD 0.00001'));
        expect(text.split(_missingPrecision), hasLength(2));
      },
    );
  }

  for (final locale in ['en', 'ar']) {
    testWidgets(
      'missing currency code is explicit in $locale without today base',
      (tester) async {
        final text = await draft(
          tester,
          recordedCode: '  ',
          recordedPlaces: null,
          locale: locale,
        );
        final label =
            locale == 'ar' ? 'العملة غير مسجّلة' : 'Currency not recorded';
        expect(text, contains('$label 1.001'));
        expect(text, contains('$label 0.001'));
        expect(
          text,
          contains(locale == 'ar' ? _missingPrecisionAr : _missingPrecision),
        );
        expect(text, isNot(contains('USD')));
        expect(text, isNot(contains('JOD')));
      },
    );
  }

  testWidgets(
    'unknown currency and absent precision never default to two decimals',
    (tester) async {
      final text = await draft(
        tester,
        recordedCode: 'ZZZ',
        recordedPlaces: null,
        total: 1.00001,
        due: 0.00001,
      );
      expect(text, contains('ZZZ 1.00001'));
      expect(text, contains('ZZZ 0.00001'));
      expect(text, contains(_missingPrecision));
    },
  );

  testWidgets(
    'legacy paid plus change exposes existing floating arithmetic without silent rounding',
    (tester) async {
      final text = await draft(
        tester,
        recordedPlaces: null,
        total: 0.101,
        paid: 0.1,
        due: 0.001,
        change: 0.2,
      );
      expect(text, contains('Paid: JOD 0.30000000000000004 · Change: JOD 0.2'));
      expect(text, contains(_missingPrecision));
    },
  );

  for (var places = 0; places <= 4; places++) {
    testWidgets('recorded precision boundary $places is honored exactly', (
      tester,
    ) async {
      final total = [1.0, 1.2, 1.23, 1.234, 1.2345][places];
      final unit = [1.0, 0.1, 0.01, 0.001, 0.0001][places];
      final text = await draft(
        tester,
        recordedPlaces: places,
        total: total,
        due: 0,
        change: unit,
        discount: unit,
        serviceCharge: unit,
      );
      expect(text, contains('*Total: JOD ${total.toStringAsFixed(places)}*'));
      expect(text, isNot(contains(_missingPrecision)));
      expect(text, isNot(contains(_unsafePrecision)));
    });
  }

  testWidgets(
    'recorded tiny debt conflicting with valid precision stays visible',
    (tester) async {
      final text = await draft(
        tester,
        recordedPlaces: 2,
        total: 1,
        paid: 1,
        due: 0.001,
        discount: 0,
        serviceCharge: 0,
        change: 0,
      );
      expect(text, contains('Still to pay: JOD 0.001'));
      expect(text, contains(_unsafePrecision));
      expect(text, isNot(contains(_missingPrecision)));
    },
  );
  for (final field in [
    'total',
    'paid',
    'discount',
    'service',
    'line',
    'change',
  ]) {
    testWidgets('recorded $field conflict selects whole-receipt raw fallback', (
      tester,
    ) async {
      final text = await draft(
        tester,
        recordedPlaces: 2,
        total: field == 'total' ? 1.001 : 1,
        paid: field == 'paid' ? 1.001 : 1,
        due: 0,
        discount: field == 'discount' ? 0.001 : 0,
        serviceCharge: field == 'service' ? 0.001 : 0,
        lineTotal: field == 'line' ? 1.001 : 1,
        change: field == 'change' ? 0.001 : 0,
      );
      expect(text, contains(_unsafePrecision));
      final expected = switch (field) {
        'total' => '*Total: JOD 1.001*',
        'paid' => 'Paid: JOD 1.001',
        'discount' => 'Discount: -JOD 0.001',
        'service' => 'Service charge (2%): JOD 0.001',
        'line' => '1 × Synthetic tea  JOD 1.001',
        'change' => 'Change: JOD 0.001',
        _ => throw StateError('Unexpected fixture field'),
      };
      expect(text, contains(expected));
      expect(
        text,
        contains(field == 'total' ? 'Paid: JOD 1.0' : '*Total: JOD 1.0*'),
      );
    });
  }
  testWidgets('arbitrarily small positive debt cannot be hidden as zero', (
    tester,
  ) async {
    final text = await draft(
      tester,
      recordedPlaces: 2,
      total: 1,
      paid: 1,
      due: 1e-300,
      discount: 0,
      serviceCharge: 0,
      change: 0,
    );
    expect(text, contains('Still to pay: JOD 1e-300'));
    expect(text, contains(_unsafePrecision));
  });
  testWidgets('precision conflict warning is explicit in Arabic', (
    tester,
  ) async {
    final text = await draft(
      tester,
      recordedPlaces: 2,
      total: 1,
      paid: 1,
      due: 0.001,
      discount: 0,
      serviceCharge: 0,
      change: 0,
      locale: 'ar',
    );
    expect(text, contains('المتبقي للدفع: JOD 0.001'));
    expect(
      text,
      contains(
        'لا يمكن تطبيق دقّة الإيصال المحفوظة بأمان على هذه المبالغ. '
        'تُعرض المبالغ دون تقريب حسب العملة أو تحويلها.',
      ),
    );
    expect(text, isNot(contains(_missingPrecisionAr)));
  });
  testWidgets(
    'missing currency code never relabels even with known precision',
    (tester) async {
      final text = await draft(tester, recordedCode: '', recordedPlaces: 3);
      expect(text, contains('*Total: Currency not recorded 1.001*'));
      expect(text, isNot(contains('USD')));
      expect(text, isNot(contains('JOD')));
      expect(text, isNot(contains(_missingPrecision)));
    },
  );
  testWidgets('unsafe minor-unit magnitude uses warned raw fallback', (
    tester,
  ) async {
    final text = await draft(
      tester,
      recordedPlaces: 2,
      total: 1e14,
      due: 0,
      discount: 0,
      serviceCharge: 0,
      change: 0,
    );
    expect(text, contains('*Total: JOD 100000000000000.0*'));
    expect(text, contains(_unsafePrecision));
  });
  testWidgets('relative tolerance never grows into substantial minor units', (
    tester,
  ) async {
    final text = await draft(
      tester,
      recordedPlaces: 2,
      total: 100000000000.001,
      due: 0,
      discount: 0,
      serviceCharge: 0,
      change: 0,
    );
    expect(text, contains(_unsafePrecision));
    expect(text, contains('JOD 100000000000.001'));
  });
  testWidgets(
    'binary source noise compatible with snapshot is not a false conflict',
    (tester) async {
      final text = await draft(
        tester,
        recordedPlaces: 2,
        total: 0.30000000000000004,
        paid: 0.3,
        due: 0,
        discount: 0,
        serviceCharge: 0,
        change: 0,
      );
      expect(text, contains('*Total: JOD 0.30*'));
      expect(text, isNot(contains(_unsafePrecision)));
    },
  );
  testWidgets(
    'long computed change sum is finite-only, not a false source-grid conflict',
    (tester) async {
      final text = await draft(
        tester,
        recordedPlaces: 2,
        total: 1,
        paid: 1,
        due: 0,
        discount: 0,
        serviceCharge: 0,
        changeComponents: List.filled(100, 0.1),
      );
      expect(text, contains('Paid: JOD 11.00 · Change: JOD 10.00'));
      expect(text, isNot(contains(_unsafePrecision)));
    },
  );

  for (final field in [
    'total',
    'paid',
    'due',
    'discount',
    'service',
    'percent',
    'quantity',
    'line',
    'change',
  ]) {
    for (final invalid in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      testWidgets('nonfinite $field $invalid cannot create a draft', (
        tester,
      ) async {
        await draft(
          tester,
          expectLaunch: false,
          total: field == 'total' ? invalid : 1.001,
          paid: field == 'paid' ? invalid : 1,
          due: field == 'due' ? invalid : 0.001,
          discount: field == 'discount' ? invalid : 0.001,
          serviceCharge: field == 'service' ? invalid : 0.002,
          servicePercent: field == 'percent' ? invalid : 2,
          quantity: field == 'quantity' ? invalid : 1,
          lineTotal: field == 'line' ? invalid : 1.001,
          change: field == 'change' ? invalid : 0.002,
        );
      });
    }
  }

  testWidgets(
    'finite change components overflowing their sum cannot create a draft',
    (tester) async {
      await draft(
        tester,
        expectLaunch: false,
        changeComponents: [1e308, 1e308],
      );
    },
  );
  testWidgets(
    'finite paid and change overflowing gross paid cannot create a draft',
    (tester) async {
      await draft(
        tester,
        expectLaunch: false,
        paid: 1e308,
        change: 1e308,
        locale: 'ar',
      );
    },
  );
  testWidgets('negative finite saved return amounts are not rejected', (
    tester,
  ) async {
    final text = await draft(
      tester,
      total: -1.001,
      paid: -1,
      due: 0,
      change: 0,
      quantity: -1,
      lineTotal: -1.001,
    );
    expect(text, contains('*Total: JOD -1.001*'));
    expect(text, contains('Paid: JOD -1.000'));
    expect(text, contains('-1 × Synthetic tea  JOD -1.001'));
  });
}
