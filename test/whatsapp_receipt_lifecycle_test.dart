import 'dart:async';
import 'dart:io';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/branch_settings.dart';
import 'package:cave_restaurants/core/services/loyalty_cache.dart';
import 'package:cave_restaurants/core/services/shop_service.dart';
import 'package:cave_restaurants/features/shared/whatsapp_receipt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

const _shop = ShopProfile(name: 'Synthetic cafe', baseCurrency: 'USD');
const _sale = OrderEntity(
  id: 4,
  receiptNumber: 'SYNTHETIC-4',
  userId: 1,
  subtotal: 10,
  discountAmount: 1,
  taxAmount: 0,
  serviceCharge: 2,
  serviceChargePercent: 20,
  totalAmount: 11,
  paidAmount: 7,
  dueAmount: 4,
  currencyCode: 'USD',
  currencyDecimalPlaces: 2,
  exchangeRate: 1,
  paymentMethod: 'split',
  status: 'due',
  createdAt: '2026-01-02T12:30:00Z',
  source: 'web',
  reviewToken: 'synthetic-private-review-token',
  fulfillmentStatus: 'preparing',
);
const _item = OrderItemEntity(
  id: 1,
  orderId: 4,
  productId: 1,
  productName: 'Synthetic tea',
  qty: 2,
  unitPrice: 5,
  discount: 0,
  lineTotal: 10,
);
const _change = OrderTenderEntity(
  id: 1,
  orderId: 4,
  kind: 'change',
  currencyCode: 'USD',
  amount: 3,
  amountInBase: 3,
);

class _Shop extends ShopService {
  Completer<ShopProfile>? pending;
  var reads = 0;

  @override
  Future<ShopProfile> getProfile() {
    reads++;
    return pending?.future ?? Future.value(_shop);
  }
}

class _ReceiptHost extends ConsumerWidget {
  const _ReceiptHost({
    required this.onStarted,
    required this.items,
    required this.tenders,
    this.phone,
  });

  final void Function(Future<void>) onStarted;
  final List<OrderItemEntity> items;
  final List<OrderTenderEntity> tenders;
  final String? phone;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ElevatedButton(
    onPressed:
        () => onStarted(
          sendReceiptOnWhatsApp(
            context,
            ref,
            sale: _sale,
            items: items,
            tenders: tenders,
            phone: phone,
            card: const LoyaltyCardInfo(
              id: 'synthetic-private-card',
              stamps: 8,
            ),
          ),
        ),
    child: const Text('receipt'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  late Directory root;
  late PathProviderPlatform previousPaths;
  late _Shop shop;
  late List<Uri> launches;
  late ValueNotifier<bool> showHost;
  late List<Future<void>> receipts;
  late List<Object> receiptErrors;
  late int completedReceipts;
  late Future<bool> Function()? launchResult;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('restaurants-receipt-qa-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    await AppDatabase.instance.init();
    await ThisBranch.save(
      const ShopBranch(id: 'synthetic', nameEn: 'Synthetic branch'),
    );
    await LoyaltyCache.replace(
      const LoyaltySettings(enabled: true, rewardEn: 'Synthetic reward'),
      {},
    );
    shop = _Shop();
    launches = [];
    showHost = ValueNotifier(true);
    receipts = [];
    receiptErrors = [];
    completedReceipts = 0;
    launchResult = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, (call) async {
          if (call.method != 'launch') {
            throw StateError('Unexpected URL launcher method: ${call.method}');
          }
          launches.add(Uri.parse((call.arguments as Map)['url'] as String));
          return launchResult == null ? true : await launchResult!();
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, null);
    showHost.dispose();
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  Future<void> open(
    WidgetTester tester, {
    String locale = 'en',
    String? phone = '03 123 456',
    bool pushed = false,
    List<OrderItemEntity> items = const [_item],
    List<OrderTenderEntity> tenders = const [_change],
  }) async {
    final host = Scaffold(
      body: ValueListenableBuilder<bool>(
        valueListenable: showHost,
        builder:
            (context, visible, child) =>
                visible
                    ? _ReceiptHost(
                      items: items,
                      tenders: tenders,
                      phone: phone,
                      onStarted: (receipt) {
                        // Observe the real async result without allowing an expected
                        // red-regression error to escape the harness.
                        receipts.add(
                          receipt.then<void>(
                            (_) => completedReceipts++,
                            onError: (Object error, StackTrace stack) {
                              receiptErrors.add(error);
                              completedReceipts++;
                            },
                          ),
                        );
                      },
                    )
                    : const Text('host removed'),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          shopServiceProvider.overrideWithValue(shop),
          moneyFormatterProvider.overrideWithValue(
            (amount, {code}) => '\$${amount.toStringAsFixed(2)}',
          ),
        ],
        child: MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: supportedLocales,
          home:
              pushed
                  ? Builder(
                    builder:
                        (context) => Scaffold(
                          body: ElevatedButton(
                            onPressed:
                                () => Navigator.of(context).push<void>(
                                  MaterialPageRoute(builder: (_) => host),
                                ),
                            child: const Text('underlying home'),
                          ),
                        ),
                  )
                  : host,
        ),
      ),
    );
    await tester.pump();
    if (pushed) {
      await tester.tap(find.text('underlying home'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('receipt'));
    await tester.pumpAndSettle();
  }

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    await tester.pump();
    for (var attempt = 0; !done() && attempt < 200; attempt++) {
      // SQLite uses real asynchronous work, while the widget clock is fake.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(done(), isTrue, reason: 'Receipt operation did not finish');
  }

  Future<void> finish(WidgetTester tester) async {
    await waitFor(tester, () => completedReceipts == receipts.length);
    await tester.pumpAndSettle();
  }

  testWidgets('host disposal during local profile read cancels safely', (
    tester,
  ) async {
    shop.pending = Completer<ShopProfile>();
    await open(tester);
    await tester.tap(find.text('Open WhatsApp'));
    await tester.pumpAndSettle();
    expect(shop.reads, 1);

    showHost.value = false;
    await tester.pump();
    shop.pending!.complete(_shop);
    await finish(tester);

    expect(receiptErrors, isEmpty);
    expect(launches, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('host disposal while number dialog is open cancels safely', (
    tester,
  ) async {
    await open(tester);
    showHost.value = false;
    await tester.pump();
    await tester.tap(find.text('Open WhatsApp'));
    await finish(tester);

    expect(shop.reads, 0);
    expect(receiptErrors, isEmpty);
    expect(launches, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repeated cancel, back and barrier dismiss dispose phone input', (
    tester,
  ) async {
    await open(tester);
    for (final dismissal in ['cancel', 'back', 'barrier']) {
      final controller =
          tester.widget<TextField>(find.byType(TextField)).controller!;
      switch (dismissal) {
        case 'cancel':
          await tester.tap(find.text('Cancel'));
          break;
        case 'back':
          await tester.binding.handlePopRoute();
          break;
        case 'barrier':
          await tester.tapAt(const Offset(5, 5));
          break;
      }
      await finish(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(() => controller.addListener(() {}), throwsFlutterError);
      expect(shop.reads, 0);
      expect(launches, isEmpty);
      expect(receiptErrors, isEmpty);
      expect(tester.takeException(), isNull);
      if (dismissal != 'barrier') {
        await tester.tap(find.text('receipt'));
        await tester.pumpAndSettle();
      }
    }
  });

  for (final locale in ['en', 'ar']) {
    testWidgets('empty normalized recipient stays in the $locale dialog', (
      tester,
    ) async {
      await open(tester, locale: locale, phone: '');
      final t = AppLocalizations(Locale(locale));
      for (final value in ['', '   ', 'letters only', '00']) {
        await tester.enterText(find.byType(TextField), value);
        await tester.tap(find.text(t.tr('waReceiptSend')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(t.tr('requiredField')), findsOneWidget);

        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(shop.reads, 0);
        expect(launches, isEmpty);
      }
      await tester.tap(find.text(t.tr('cancel')));
      await finish(tester);
      expect(receiptErrors, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('nonempty international recipient submits by keyboard', (
    tester,
  ) async {
    await open(tester, phone: '+33 6 12 34 56 78');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await finish(tester);
    expect(receiptErrors, isEmpty);
    expect(launches.single.path, '/33612345678');
    expect(tester.takeException(), isNull);
  });

  for (final keyboard in [false, true]) {
    testWidgets(
      'immediate send plus ${keyboard ? 'keyboard submit' : 'send tap'} never pops the pushed receipt host',
      (tester) async {
        await open(tester, pushed: true);
        // No intervening frame. Flutter may block a second pointer hit once
        // the dialog pops; the real IME event separately exercises submission.
        await tester.tap(find.text('Open WhatsApp'));
        if (keyboard) {
          await tester.testTextInput.receiveAction(TextInputAction.done);
        } else {
          await tester.tap(find.text('Open WhatsApp'), warnIfMissed: false);
        }
        await finish(tester);
        expect(find.text('receipt'), findsOneWidget);
        expect(find.text('underlying home'), findsNothing);
        expect(launches.length, lessThanOrEqualTo(1));
        expect(receiptErrors, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final throws in [false, true]) {
    testWidgets('launch failure (throws: $throws) reports once without retry', (
      tester,
    ) async {
      launchResult = () async {
        if (throws) throw PlatformException(code: 'synthetic-launch-failure');
        return false;
      };
      await open(tester);
      await tester.tap(find.text('Open WhatsApp'));
      await finish(tester);
      expect(receiptErrors, isEmpty);
      expect(launches, hasLength(1));
      expect(
        find.text(AppLocalizations(const Locale('en')).tr('waReceiptFailed')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'late launch failure (throws: $throws) never toasts disposed host',
      (tester) async {
        final result = Completer<bool>();
        launchResult = () => result.future;
        await open(tester);
        await tester.tap(find.text('Open WhatsApp'));
        await waitFor(tester, () => launches.isNotEmpty);
        showHost.value = false;
        await tester.pump();
        if (throws) {
          result.completeError(
            PlatformException(code: 'synthetic-launch-failure'),
          );
        } else {
          result.complete(false);
        }
        await finish(tester);
        expect(receiptErrors, isEmpty);
        expect(launches, hasLength(1));
        expect(
          find.text(AppLocalizations(const Locale('en')).tr('waReceiptFailed')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('draft keeps receipt snapshots, amounts and Restaurants privacy', (
    tester,
  ) async {
    final items = [_item];
    final tenders = [_change];
    await open(tester, phone: '٠٣ ١٢٣ ٤٥٦', items: items, tenders: tenders);
    // A caller reusing its lists must not change the receipt already requested.
    items.clear();
    tenders.clear();
    await tester.tap(find.text('Open WhatsApp'));
    await finish(tester);

    expect(receiptErrors, isEmpty);
    expect(launches, hasLength(1));
    final uri = launches.single;
    expect(uri.scheme, 'https');
    expect(uri.host, 'wa.me');
    expect(uri.path, '/9613123456');
    final text = uri.queryParameters['text']!;
    expect(text, contains('*Synthetic cafe* - Synthetic branch'));
    expect(text, contains('Receipt SYNTHETIC-4'));
    expect(text, contains('2 × Synthetic tea  USD 10.00'));
    expect(text, contains('Discount: -USD 1.00'));
    expect(text, contains('Service charge (20%): USD 2.00'));
    expect(text, contains('*Total: USD 11.00*'));
    expect(text, contains('Paid: USD 10.00 · Change: USD 3.00'));
    expect(text, contains('Still to pay: USD 4.00'));
    expect(text, isNot(contains('disabled.invalid')));
    expect(text, isNot(contains('synthetic-private')));
    expect(text, isNot(contains('Stamps')));
    expect(text, isNot(contains('Track your order')));
    expect(text, isNot(contains('How was it?')));
    expect(tester.takeException(), isNull);
  });
}
