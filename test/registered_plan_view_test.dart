import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/addon.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/settings/widgets/registered_plan_view.dart';
import 'package:cave_restaurants/features/shared/profile_ui.dart';

const _plan = ShopPlanOption(
  id: 'p1',
  name: 'POS Pro',
  nameAr: 'نقطة مبيع برو',
  price: 29.99,
  currency: 'USD',
  billingCycle: 'monthly',
  tier: 'epic',
  includedAddons: [IncludedAddonRef('funnel', 1)],
);

const _catalog = {
  'funnel': AddonOption(
    id: 'funnel',
    name: 'Sales funnel',
    nameAr: 'قمع المبيعات',
    features: ['SALES_FUNNEL'],
    price: 3,
  ),
  'display': AddonOption(
    id: 'display',
    name: 'Customer display',
    nameAr: 'شاشة الزبون',
    features: ['CUSTOMER_DISPLAY'],
    price: 3,
  ),
};

Widget _app(Widget child, {String locale = 'en'}) => MaterialApp(
  locale: Locale(locale),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

RegisteredPlanView _view({
  ShopSubscription? sub,
  bool refreshing = false,
  VoidCallback? onRefresh,
  VoidCallback? onManage,
}) => RegisteredPlanView(
  sub:
      sub ??
      ShopSubscription(
        planId: 'p1',
        planName: 'POS Pro',
        status: 'active',
        endDate: DateTime.now().add(const Duration(days: 20)),
        addons: const [RunningAddon(addonId: 'display', units: 1)],
      ),
  plan: _plan,
  catalogById: _catalog,
  refreshing: refreshing,
  lastChecked: null,
  onRefresh: onRefresh ?? () {},
  onManage: onManage,
);

void main() {
  testWidgets('shows the plan, what it includes and the add-ons on top', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(_view()));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('registered-plan')), findsOneWidget);
    expect(find.text('POS Pro'), findsWidgets);
    expect(find.byKey(const Key('included-funnel')), findsOneWidget);
    expect(find.byKey(const Key('running-display')), findsOneWidget);
    expect(find.text('Customer display'), findsOneWidget);
  });

  testWidgets('the refresh button asks for the plan again, and waits', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var refreshed = 0;
    await tester.pumpWidget(_app(_view(onRefresh: () => refreshed++)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('refresh-plan')));
    expect(refreshed, 1);

    await tester.pumpWidget(
      _app(_view(refreshing: true, onRefresh: () => refreshed++)),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const Key('refresh-plan')),
      warnIfMissed: false,
    );
    expect(refreshed, 1, reason: 'no second request while one is running');
  });

  testWidgets('changing the plan is a button to the web', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var opened = 0;
    await tester.pumpWidget(_app(_view(onManage: () => opened++)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manage-plan-web')));
    expect(opened, 1);

    await tester.pumpWidget(_app(_view()));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manage-plan-web')), findsNothing);
  });

  testWidgets('Arabic: names come in Arabic and nothing overflows', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(_view(onManage: () {}), locale: 'ar'));
    await tester.pumpAndSettle();
    expect(find.text('نقطة مبيع برو'), findsWidgets);
    expect(find.text('شاشة الزبون'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('MirrorInRtl', () {
    Widget host(TextDirection d) => Directionality(
      textDirection: d,
      child: const MirrorInRtl(child: Icon(Icons.menu_open)),
    );

    testWidgets('flips the icon in right-to-left only', (tester) async {
      await tester.pumpWidget(host(TextDirection.ltr));
      expect(find.byType(Transform), findsNothing);
      await tester.pumpWidget(host(TextDirection.rtl));
      final flip = tester.widget<Transform>(find.byType(Transform));
      expect(flip.transform.getRow(0)[0], -1);
    });
  });

  group('profile pieces', () {
    testWidgets('a missing value shows a dash and initials stand in', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const ProfileFacts(
            title: 'Details',
            facts: [
              ProfileFact(Icons.phone, 'Phone', null),
              ProfileFact(Icons.email, 'Email', 'a@b.c', ltr: true),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('—'), findsOneWidget);
      expect(find.text('a@b.c'), findsOneWidget);
      expect(initialsOf('Rita Haddad'), 'RH');
      expect(initialsOf('  '), '?');
      expect(initialsOf(null, fallback: 'S'), 'S');
    });
  });

  group('AccountIdentity.fromLookup', () {
    test('reads sign-in methods, verification and dates', () {
      final id = AccountIdentity.fromLookup({
        'emailVerified': true,
        'createdAt': '1700000000000',
        'lastLoginAt': '1710000000000',
        'providerUserInfo': [
          {'providerId': 'google.com'},
          {'providerId': 'password'},
        ],
      });
      expect(id.usesGoogle, isTrue);
      expect(id.usesPassword, isTrue);
      expect(id.emailVerified, isTrue);
      expect(id.createdAt, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(
        id.lastLoginAt,
        DateTime.fromMillisecondsSinceEpoch(1710000000000),
      );
    });

    test('missing fields are empty, not errors', () {
      final id = AccountIdentity.fromLookup({});
      expect(id.providers, isEmpty);
      expect(id.emailVerified, isFalse);
      expect(id.createdAt, isNull);
    });
  });
}
