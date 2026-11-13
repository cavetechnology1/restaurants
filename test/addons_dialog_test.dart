// The Add-ons section and dialog through real widgets, with the cloud
// replaced by a fake: what is running, why one cannot be added, building an
// order, paying (Whish page opens / cash request / nothing to pay) and the
// server's refusal.
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';
import 'package:cave_restaurants/features/settings/widgets/addons_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeAddonsApi implements AddonsApi {
  FakeAddonsApi(this.items);
  final List<AddonOption> items;
  final orders = <Map<String, dynamic>>[];
  AddonOrderResult result = const AddonOrderResult(
    status: 'pending',
    amount: 5,
  );
  Object? failure;
  DiscountCode? code = const DiscountCode(id: 'c1', code: 'FREE', value: 100);

  @override
  Future<List<AddonOption>> catalog() async => items;
  @override
  Future<AddonOrderResult> order({
    required String shopId,
    required List<Map<String, dynamic>> items,
    required String cycle,
    required String method,
    String? discountCodeId,
    BillingQuote? quote,
  }) async {
    orders.add({
      'items': items,
      'cycle': cycle,
      'method': method,
      'discountCodeId': discountCodeId,
      'quote': quote,
    });
    if (failure != null) throw failure!;
    return result;
  }

  @override
  Future<String> verify(String externalId) async => 'pending';
  @override
  Future<({DiscountCode? code, String? error})> discount(String text) async => (
    code: code,
    error: null,
  );
}

const analytics = AddonOption(
  id: 'analytics',
  name: 'Analytics',
  features: ['ANALYTICS'],
  price: 5,
  regularPrice: 10,
  category: 'insights',
);
const branches = AddonOption(
  id: 'branches',
  name: 'Branches',
  kind: 'quantity',
  features: ['BRANCHES'],
  allowanceKey: 'branches',
  allowanceAmount: 1,
  minUnits: 1,
  maxUnits: 3,
  unitName: 'branch',
  price: 4,
  category: 'capacity',
);
const funnel = AddonOption(
  id: 'funnel',
  name: 'Funnel',
  features: ['SALES_FUNNEL'],
  requires: ['ANALYTICS'],
  price: 3,
);
const gallery = AddonOption(
  id: 'gallery',
  name: 'Gallery',
  features: ['MULTI_IMAGES'],
  price: 2,
);

ShopSubscription subscription({
  List<String> features = const ['ONLINE_STORE', 'MULTI_IMAGES'],
  List<RunningAddon> addons = const [],
}) => ShopSubscription(
  planId: 'pro',
  planName: 'Pro',
  status: 'active',
  features: features,
  addons: addons,
  entitlementVersion: 2,
);

Future<FakeAddonsApi> pump(
  WidgetTester tester, {
  ShopSubscription? sub,
  List<AddonOption> catalog = const [analytics, branches, funnel, gallery],
  Locale locale = const Locale('en'),
}) async {
  final api = FakeAddonsApi(catalog);
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  var refreshed = 0;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        addonsApiProvider.overrideWithValue(api),
        shopProfileProvider.overrideWith(
          (_) async => const ShopProfile(name: 'Shop', baseCurrency: 'USD'),
        ),
        supportContactProvider.overrideWith(
          (_) async => const SupportContact(whatsapp: '+96181804403'),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: AddonsSection(
              shopId: 'shop',
              sub: sub ?? subscription(),
              onChanged: () async => refreshed++,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Future<void> openDialog(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('open-addons')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'a failed illustration leaves the original-priced add action usable',
    (tester) async {
      const pictured = AddonOption(
        id: 'pictured',
        name: 'Illustrated feature',
        features: ['ANALYTICS'],
        price: 5,
        imageUrl: 'https://example.invalid/art.webp',
      );
      await pump(tester, catalog: const [pictured]);
      await openDialog(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('add-pictured')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('remove-pictured')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('says there are no add-ons yet and offers the dialog', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('No add-ons yet.'), findsOneWidget);
    expect(find.byKey(const Key('open-addons')), findsOneWidget);
  });

  testWidgets('lists a running add-on with renew', (tester) async {
    await pump(
      tester,
      sub: subscription(
        features: const ['ANALYTICS', 'BRANCHES'],
        addons: [
          RunningAddon(
            addonId: 'branches',
            units: 2,
            endDate: DateTime.now().add(const Duration(days: 2)),
          ),
        ],
      ),
    );
    expect(find.byKey(const Key('running-branches')), findsOneWidget);
    expect(find.textContaining('2 × branch'), findsOneWidget);
    expect(find.byKey(const Key('renew-branches')), findsOneWidget);
  });

  testWidgets('shows the reason an add-on cannot be added', (tester) async {
    await pump(tester);
    await openDialog(tester);
    expect(
      tester.widget<Text>(find.byKey(const Key('blocked-gallery'))).data,
      'Included in your plan',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('blocked-funnel'))).data,
      contains('Needs'),
    );
    expect(find.byKey(const Key('add-analytics')), findsOneWidget);
  });

  testWidgets('builds an order and totals it for the cycle', (tester) async {
    await pump(tester);
    await openDialog(tester);
    await tester.tap(find.byKey(const Key('add-analytics')));
    await tester.tap(find.byKey(const Key('more-branches')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('add-branches')));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('addons-total')).first,
        matching: find.textContaining('13'),
      ),
      findsNothing,
    ); // key is on the Text itself
    expect(
      tester.widget<Text>(find.byKey(const Key('addons-total'))).data,
      contains('13'),
    );
    await tester.tap(find.text('Yearly'));
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const Key('addons-total'))).data,
      contains('130'),
    );
  });

  testWidgets('keeps the quantity inside the range', (tester) async {
    await pump(tester);
    await openDialog(tester);
    for (var i = 0; i < 6; i++) {
      await tester.tap(
        find.byKey(const Key('more-branches')),
        warnIfMissed: false,
      );
      await tester.pump();
    }
    expect(
      tester.widget<Text>(find.byKey(const Key('units-branches'))).data,
      '3',
    );
  });

  testWidgets('asks Cave to confirm a cash payment', (tester) async {
    final api = await pump(tester);
    await openDialog(tester);
    await tester.tap(find.byKey(const Key('add-analytics')));
    await tester.pump();
    await tester.tap(find.text('Cash (if Whish isn\'t available)'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('addons-confirm')));
    await tester.pumpAndSettle();
    expect(api.orders, hasLength(1));
    expect(api.orders.single['method'], 'cash');
    expect(api.orders.single['items'], [
      {'addonId': 'analytics', 'units': 1},
    ]);
    expect(find.byKey(const Key('addons-confirm')), findsNothing); // closed
  });

  testWidgets('a renewal goes to the server as a renewal', (tester) async {
    final api = await pump(
      tester,
      sub: subscription(
        features: const ['ANALYTICS'],
        addons: [
          RunningAddon(
            addonId: 'analytics',
            units: 1,
            endDate: DateTime.now().add(const Duration(days: 2)),
          ),
        ],
      ),
    );
    await tester.tap(find.byKey(const Key('renew-analytics')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cash (if Whish isn\'t available)'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('addons-confirm')));
    await tester.pumpAndSettle();
    expect(api.orders.single['items'], [
      {'addonId': 'analytics', 'units': 1, 'renew': true},
    ]);
  });

  testWidgets(
    'a subscription-only code shows guidance without discounting add-ons',
    (tester) async {
      final api = await pump(tester);
      api.code = const DiscountCode(
        id: 'restricted',
        code: 'PLANONLY',
        value: 100,
        eligiblePlanIds: ['pro'],
      );
      await openDialog(tester);
      await tester.tap(find.byKey(const Key('add-analytics')));
      await tester.pump();
      await tester.enterText(find.byKey(const Key('addon-code')), 'PLANONLY');
      await tester.tap(find.byKey(const Key('addon-apply')));
      await tester.pumpAndSettle();
      expect(find.text('This offer is for a different plan'), findsOneWidget);
      expect(find.byKey(const Key('addons-free')), findsNothing);
      await tester.tap(find.text('Continue without code'));
      await tester.pumpAndSettle();
      expect(find.text('This offer is for a different plan'), findsNothing);
    },
  );

  testWidgets('an order that costs nothing is activated right away', (
    tester,
  ) async {
    final api = await pump(tester);
    api.result = const AddonOrderResult(status: 'paid');
    await openDialog(tester);
    await tester.tap(find.byKey(const Key('add-analytics')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('addon-code')), 'FREE');
    await tester.tap(find.byKey(const Key('addon-apply')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('addons-free')), findsOneWidget);
    await tester.tap(find.byKey(const Key('addons-confirm')));
    await tester.pumpAndSettle();
    expect(api.orders.single['discountCodeId'], 'c1');
  });

  testWidgets('the server’s refusal is shown and the order is kept', (
    tester,
  ) async {
    final api = await pump(tester);
    api.failure = Exception(
      'MAX_UNITS: You already have the most of this add-on.',
    );
    await openDialog(tester);
    await tester.tap(find.byKey(const Key('add-analytics')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('addons-confirm')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const Key('addons-error'))).data,
      'You already have the most of this add-on.',
    );
    expect(find.byKey(const Key('remove-analytics')), findsOneWidget);
  });

  testWidgets('filters by category and speaks Arabic', (tester) async {
    await pump(tester, locale: const Locale('ar'));
    expect(find.text('الإضافات'), findsWidgets);
    await openDialog(tester);
    await tester.tap(find.byKey(const Key('category-capacity')));
    await tester.pump();
    expect(find.byKey(const Key('addon-analytics')), findsNothing);
    expect(find.byKey(const Key('addon-branches')), findsOneWidget);
  });
  testWidgets(
    'JOD .001 stays a paid add-on and passes its exact displayed quote',
    (tester) async {
      final api = await pump(
        tester,
        catalog: const [
          AddonOption(
            id: 'tiny',
            name: 'Tiny',
            features: ['ANALYTICS'],
            price: .001,
            currency: 'JOD',
          ),
        ],
      );
      await openDialog(tester);
      await tester.tap(find.byKey(const Key('add-tiny')));
      await tester.pump();
      expect(find.byKey(const Key('addons-free')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const Key('addons-total'))).data,
        contains('0.001'),
      );
      await tester.tap(find.text("Cash (if Whish isn't available)"));
      await tester.pump();
      await tester.tap(find.byKey(const Key('addons-confirm')));
      await tester.pumpAndSettle();
      expect(api.orders.single['method'], 'cash');
      expect((api.orders.single['quote'] as BillingQuote).total, .001);
    },
  );
}
