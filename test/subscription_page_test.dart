// Settings > Subscription with providers overridden (no database/network):
// the shop's one plan. Signed out asks to sign in; no shop points to
// Shop; offline shows what the saved license allows plus "needs
// internet"; online lists the shop's payments.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/settings/widgets/registered_plan_view.dart';
import 'package:cave_restaurants/features/settings/widgets/subscription_page.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';
import 'package:cave_restaurants/core/models/referral.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/models/addon.dart';

LicenseStatus _status(LicensePayload? license) => evaluateLicense(
  license,
  ClockHealth(
    effectiveNow: DateTime(2026, 9, 24),
    rollbackDetected: false,
    tampered: false,
    rollbackRuntime: Duration.zero,
  ),
);

final _license = LicensePayload(
  licenseId: 'sub1',
  shopId: 'shop1',
  planId: 'p1',
  planName: 'POS Pro',
  tier: 'epic',
  limits: const {'products': 5000, 'customers': null},
  features: const ['DESKTOP_POS', 'DESKTOP_SYNC'],
  expiresAt: DateTime(2027, 1, 1),
  issuedAt: DateTime(2026, 9, 1),
);

class _FakeAddonsApi implements AddonsApi {
  @override
  Future<List<AddonOption>> catalog() async => const [
    AddonOption(
      id: 'funnel',
      name: 'Sales funnel',
      features: ['SALES_FUNNEL'],
      price: 3,
    ),
    AddonOption(
      id: 'team',
      name: 'Team seats',
      kind: 'quantity',
      allowanceKey: 'staffSeats',
      allowanceAmount: 1,
      maxUnits: 20,
      unitName: 'seat',
      price: 2,
    ),
  ];
  @override
  Future<AddonOrderResult> order({
    required String shopId,
    required List<Map<String, dynamic>> items,
    required String cycle,
    required String method,
    String? discountCodeId,
    BillingQuote? quote,
  }) async => const AddonOrderResult(status: 'pending');
  @override
  Future<String> verify(String externalId) async => 'pending';
  @override
  Future<({DiscountCode? code, String? error})> discount(String text) async => (
    code: null,
    error: null,
  );
}

class _FakeCloud extends CloudSyncService {
  final activationCalls = <({String? code, String? request})>[];
  DiscountCode offer = const DiscountCode(
    id: 'full',
    code: 'WELCOME',
    value: 100,
  );

  @override
  Future<({bool found, DiscountCode? code, String? error})>
  fetchGlobalDiscountCode(String rawCode) async => (
    found: true,
    code: offer,
    error: null,
  );

  @override
  Future<void> activateFreePlan({
    required String shopId,
    required String planId,
    String? discountCodeId,
    BillingQuote? quote,
    String? requestId,
  }) async {
    activationCalls.add((code: discountCodeId, request: requestId));
    throw StateError('Temporarily unavailable');
  }

  @override
  Future<ShopSubscription?> fetchShopSubscription(String shopId) async =>
      const ShopSubscription(
        planId: 'p1',
        planName: 'POS Pro',
        status: 'active',
        features: ['DESKTOP_POS', 'DESKTOP_SYNC'],
      );

  @override
  Future<List<ShopPlanOption>> fetchShopPlans(String shopId) async => const [
    ShopPlanOption(
      id: 'p1',
      name: 'POS Pro',
      price: 29.99,
      regularPrice: 99.99,
      currency: 'USD',
      billingCycle: 'monthly',
      tier: 'epic',
      features: ['DESKTOP_POS'],
      imageUrl: 'https://disabled.invalid',
      featureDescriptions: [
        'Everything in Menu, plus:',
        'One',
        'Two',
        'Three',
        'Four',
        'Five',
      ],
      includedAddons: [
        IncludedAddonRef('funnel', 1),
        IncludedAddonRef('team', 3),
        IncludedAddonRef('gone', 1),
      ],
    ),
  ];
}

Widget _host({
  String? email,
  String? shopId,
  bool online = true,
  LicensePayload? license,
  Map<String, int?> capacity = LicenseService.freeTierLimits,
  List<ShopPayment> payments = const [],
  _FakeCloud? cloud,
}) {
  return ProviderScope(
    overrides: [
      localCapacityProvider.overrideWith((_) async => capacity),
      addonsApiProvider.overrideWithValue(_FakeAddonsApi()),
      cloudSyncLinkedEmailProvider.overrideWith((_) async => email),
      cloudSyncLinkedShopIdProvider.overrideWith((_) async => shopId),
      isOnlineProvider.overrideWith((_) => Stream.value(online)),
      licenseStatusProvider.overrideWith((_) => Stream.value(_status(license))),
      shopPaymentsProvider.overrideWith((_) async => payments),
      cloudSyncServiceProvider.overrideWithValue(cloud ?? _FakeCloud()),
      supportContactProvider.overrideWith(
        (_) async => const SupportContact(whatsapp: '+96181804403'),
      ),
      personalOffersProvider.overrideWith(
        (ref, shopId) async => [
          PersonalOffer(
            code: 'BACK-7KQ3M',
            percent: 20,
            endDate: DateTime(2030, 10, 7),
            isReferral: false,
          ),
        ],
      ),
      referralInfoProvider.overrideWith(
        (ref, shopId) async => ReferralInfo.fromMap({
          'code': 'NGHKWX',
          'link': 'https://disabled.invalid',
          'invited': 2,
          'rewarded': 1,
        }),
      ),
    ],
    child: const MaterialApp(
      localizationsDelegates: [AppLocalizations.delegate],
      supportedLocales: supportedLocales,
      home: Scaffold(body: SubscriptionPage()),
    ),
  );
}

/// The in-app plan dialog and add-on shop sit behind [planRegistrationOnWeb];
/// these tests keep them working in case it is switched off.
void _inApp(String name, Future<void> Function(WidgetTester) body) {
  testWidgets(name, (tester) async {
    planRegistrationOnWeb = false;
    addTearDown(() => planRegistrationOnWeb = true);
    await body(tester);
  });
}

void main() {
  for (final employees in [1, 3]) {
    testWidgets(
      'free catalog summary reports $employees employees without claiming registration',
      (tester) async {
        await tester.pumpWidget(
          _host(
            capacity: {'products': 0, 'customers': 0, 'cashiers': employees},
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Free local catalog'), findsOneWidget);
        expect(
          find.textContaining('Local employee allowance: $employees,'),
          findsOneWidget,
        );
        expect(find.text('Registered Free'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('signed out: free tier summary and a sign-in prompt', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    expect(find.textContaining('Free'), findsWidgets);
    expect(find.text('Sign in first'), findsOneWidget);
    expect(find.text('Payment history'), findsNothing);
  });

  testWidgets('signed in without a shop points to the Shop page', (
    tester,
  ) async {
    await tester.pumpWidget(_host(email: 'rita@example.com'));
    await tester.pumpAndSettle();

    expect(find.text('Open shop settings'), findsOneWidget);
  });

  testWidgets('offline: the saved license still shows what is allowed', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 'shop1',
        online: false,
        license: _license,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('POS Pro'), findsOneWidget);
    // Cloud plan quotas do not cap the local catalog.
    expect(find.textContaining('5000'), findsNothing);
    expect(find.textContaining('Unlimited'), findsOneWidget);
    expect(find.text('Connect to the internet to see this.'), findsOneWidget);
  });

  testWidgets('online: the shop payment history is listed, formatted', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 'shop1',
        license: _license,
        payments: [
          ShopPayment(
            id: 'a',
            amount: 29.99,
            currency: 'USD',
            status: 'paid',
            method: 'whish',
            description: 'POS Pro',
            createdAt: DateTime(2026, 9, 1, 10, 30),
          ),
          ShopPayment(
            id: 'b',
            amount: 900000,
            currency: 'LBP',
            status: 'pending',
            method: 'cash',
            createdAt: DateTime(2026, 8, 1),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Payment history'), findsOneWidget);
    expect(find.text(r'$29.99'), findsOneWidget);
    expect(find.text('900,000 ل.ل'), findsOneWidget);
    expect(find.text('Paid'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
  });

  _inApp('a pending cash payment blocks paying again and can be cancelled', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 'shop1',
        license: _license,
        payments: [
          ShopPayment(
            id: 'c1',
            amount: 29.99,
            currency: 'USD',
            status: 'pending',
            method: 'cash',
            planId: 'p1',
            createdAt: DateTime(2026, 9, 20),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('waiting for Cave to confirm'), findsOneWidget);
    expect(find.text('Cancel request'), findsOneWidget);
    final renew = tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text('Renew or change plan'),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    );
    expect(renew.onPressed, isNull);
  });

  testWidgets('paid payments offer an invoice; others do not', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 'shop1',
        license: _license,
        payments: [
          ShopPayment(
            id: 'a',
            amount: 29.99,
            currency: 'USD',
            status: 'paid',
            method: 'whish',
            planId: 'p1',
            createdAt: DateTime(2026, 9, 1),
          ),
          ShopPayment(
            id: 'b',
            amount: 29.99,
            currency: 'USD',
            status: 'cancelled',
            method: 'cash',
            planId: 'p1',
            createdAt: DateTime(2026, 8, 1),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Invoice'), findsOneWidget);
    await tester.tap(find.byTooltip('Invoice'));
    await tester.pumpAndSettle();
    expect(find.text('Save as PDF'), findsOneWidget);
    expect(find.text('Print'), findsOneWidget);
    // Payments are named after their plan.
    expect(find.text('POS Pro'), findsWidgets);
  });

  _inApp(
    'the plan picker shows a plan\'s artwork and a few lines, with the add-ons behind See everything',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 2200));
      await tester.pumpWidget(
        _host(email: 'rita@example.com', shopId: 'shop1', license: _license),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Renew or change plan'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plan-art-p1')), findsOneWidget);
      // No feature wall: the curated lines only (the first is the caption).
      expect(find.text('Everything in Menu, plus:'), findsOneWidget);
      expect(find.text('• One'), findsOneWidget);
      expect(find.text('• Five'), findsNothing); // at most four
      expect(find.byKey(const Key('included-p1-funnel')), findsNothing);
      await tester.tap(find.byKey(const Key('see-everything-p1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plan-details')), findsOneWidget);
      expect(find.text('Included add-ons'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('plan-details')),
          matching: find.text('2 add-ons included'),
        ),
        findsOneWidget,
      ); // the add-on that is gone is skipped
      expect(find.byKey(const Key('included-p1-funnel')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('plan-details')),
          matching: find.textContaining('+3 seat'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plan-details')),
          matching: find.text('Room and limits'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plan-details')),
          matching: find.textContaining('worth'),
        ),
        findsOneWidget,
      );
      // Choosing from the details selects the plan in the picker.
      await tester.tap(find.byKey(const Key('details-choose')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plan-details')), findsNothing);
      expect(find.text('Whish Pay'), findsOneWidget);
    },
  );

  _inApp('the plan picker says whether a plan includes this app', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    await tester.pumpWidget(
      _host(email: 'rita@example.com', shopId: 'shop1', license: _license),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Renew or change plan'));
    await tester.pumpAndSettle();
    expect(find.text('Includes this desktop app'), findsOneWidget);
    // A discounted plan shows its regular price struck through, and the discount.
    expect(find.byKey(const Key('plan-regular-price')), findsOneWidget);
    expect(find.text('70% off'), findsOneWidget);
    await tester.tap(find.text('POS Pro').last);
    await tester.pumpAndSettle();
    expect(find.text('Whish Pay'), findsOneWidget);
    expect(find.text("Cash (if Whish isn't available)"), findsOneWidget);
    // Help paying: WhatsApp Cave's support number, or email.
    expect(find.text('Need help paying?'), findsOneWidget);
    expect(find.text('WhatsApp us'), findsOneWidget);
    expect(
      find.text('Renewing adds a new period after your current one ends.'),
      findsOneWidget,
    );
  });

  testWidgets('offers and the invite card show when the shop has them', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 2000));
    await tester.pumpWidget(
      _host(email: 'rita@example.com', shopId: 'shop1', license: _license),
    );
    await tester.pumpAndSettle();
    expect(find.text('An offer for you: 20% off'), findsOneWidget);
    expect(
      find.text('Code BACK-7KQ3M, valid until 7/10/2030.'),
      findsOneWidget,
    );
    expect(find.text('Invite a shop, get a free month'), findsOneWidget);
    expect(find.text('2 joined · 1 free months earned'), findsOneWidget);
    expect(
      find.text('https://disabled.invalid'),
      findsOneWidget,
    );
  });
  _inApp('an offer for another plan leaves regular-price checkout available', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cloud =
        _FakeCloud()
          ..offer = const DiscountCode(
            id: 'scope',
            code: 'PLANONLY',
            value: 100,
            eligiblePlanIds: ['other-plan'],
          );
    await tester.pumpWidget(
      _host(
        email: 'rita@example.com',
        shopId: 'shop1',
        license: _license,
        cloud: cloud,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Renew or change plan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('POS Pro').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'PLANONLY');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('This offer is for a different plan'), findsOneWidget);
    expect(find.text('Whish Pay'), findsOneWidget);
    expect(
      find.text('Your discount covers the full price. No payment is required.'),
      findsNothing,
    );
    expect(cloud.activationCalls, isEmpty);
    await tester.tap(find.text('Continue without code'));
    await tester.pumpAndSettle();
    expect(find.text('This offer is for a different plan'), findsNothing);
  });

  _inApp(
    'full coverage removes payment instructions and retries activation safely',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final cloud = _FakeCloud();
      await tester.pumpWidget(
        _host(
          email: 'rita@example.com',
          shopId: 'shop1',
          license: _license,
          cloud: cloud,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Renew or change plan'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('POS Pro').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'WELCOME');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text('Whish Pay'), findsNothing);
      expect(find.text('Need help paying?'), findsNothing);
      expect(
        find.text(
          'Your discount covers the full price. No payment is required.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Activate'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Activate'));
      await tester.pumpAndSettle();
      expect(cloud.activationCalls.length, 2);
      expect(cloud.activationCalls.first.code, 'full');
      expect(cloud.activationCalls.first.request, isNotNull);
      expect(
        cloud.activationCalls.last.request,
        cloud.activationCalls.first.request,
      );
    },
  );
}
