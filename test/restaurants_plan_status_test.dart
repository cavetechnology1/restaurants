import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/restaurants_plan_status.dart';
import 'package:cave_restaurants/features/settings/widgets/restaurants_plan_status_card.dart';

class Source implements RestaurantsPlanStatusSource {
  int calls = 0;
  final pending = Completer<RestaurantsPlanStatus>();
  @override
  Future<RestaurantsPlanStatus> read({required int localActorId}) {
    calls++;
    return pending.future;
  }
}

UserSession actor(String role, [int id = 1]) =>
    UserSession(id: id, username: role, displayName: role, role: role);
RestaurantsPlanStatus status({
  String product = 'restaurants',
  int id = 1,
  bool paid = true,
  DateTime? until,
}) => RestaurantsPlanStatus(
  product: product,
  namespace: 'restaurants-v1',
  localActorId: id,
  checkedAt: DateTime.now().subtract(const Duration(seconds: 1)),
  validUntil: until ?? DateTime.now().add(const Duration(minutes: 1)),
  planId: paid ? 'verified-test' : null,
  nameEn: paid ? 'Test plan' : null,
  nameAr: paid ? 'خطة اختبار' : null,
);
void main() {
  final check = find.byKey(const Key('restaurants-check-plan'));
  Future<ProviderContainer> mount(
    WidgetTester tester, {
    Source? source,
    String role = 'owner',
    bool ar = false,
  }) async {
    final c = ProviderContainer(
      overrides: [
        restaurantsPlanStatusSourceProvider.overrideWithValue(source),
      ],
    );
    c.read(currentUserProvider.notifier).state = actor(role);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          locale: Locale(ar ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(ar ? 2 : 1)),
                child: child!,
              ),
          home: const Scaffold(
            body: SingleChildScrollView(child: RestaurantsPlanStatusCard()),
          ),
        ),
      ),
    );
    return c;
  }

  test(
    'strict Restaurants product, actor, bounded freshness; no permissions',
    () {
      status().validate(1, DateTime.now());
      status(paid: false).validate(1, DateTime.now());
      for (final s in [
        status(product: 'pos'),
        status(id: 2),
        status(until: DateTime.now().subtract(const Duration(seconds: 1))),
        status(until: DateTime.now().add(const Duration(hours: 1))),
      ]) {
        expect(() => s.validate(1, DateTime.now()), throwsStateError);
      }
    },
  );
  testWidgets('unconfigured defaults free offline, no dead check', (
    tester,
  ) async {
    await mount(tester);
    expect(find.textContaining('not configured'), findsOneWidget);
    expect(find.textContaining('No account is required'), findsOneWidget);
    expect(check, findsNothing);
  });
  for (final role in ['manager', 'cashier', 'waiter', 'kitchen']) {
    testWidgets('$role denied direct mount without request', (tester) async {
      final source = Source();
      await mount(tester, source: source, role: role);
      expect(find.text('Owner access required'), findsOneWidget);
      expect(source.calls, 0);
      expect(check, findsNothing);
    });
  }
  testWidgets('explicit single flight and informational trusted response', (
    tester,
  ) async {
    final source = Source();
    await mount(tester, source: source);
    expect(source.calls, 0);
    await tester.tap(check);
    await tester.tap(check);
    await tester.pump();
    expect(source.calls, 1);
    expect(find.text('Checking status…'), findsOneWidget);
    source.pending.complete(status());
    await tester.pump();
    expect(find.text('Verified server status: Test plan'), findsOneWidget);
    expect(find.textContaining('does not grant permissions'), findsOneWidget);
    await tester.pump(const Duration(minutes: 2));
    expect(
      find.textContaining('Status expired or unavailable'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('late owner result cannot reach another actor', (tester) async {
    final source = Source();
    final c = await mount(tester, source: source);
    await tester.tap(check);
    await tester.pump();
    c.read(currentUserProvider.notifier).state = actor('owner', 2);
    source.pending.complete(status());
    await tester.pump();
    expect(find.textContaining('Verified server status:'), findsNothing);
    expect(find.text('Online status has not been checked.'), findsOneWidget);
  });
  testWidgets('source replacement and disposal discard outstanding results', (
    tester,
  ) async {
    final source = Source();
    final c = await mount(tester, source: source);
    await tester.tap(check);
    await tester.pump();
    final replacement = Source();
    c.updateOverrides([
      restaurantsPlanStatusSourceProvider.overrideWithValue(replacement),
    ]);
    await tester.pump();
    source.pending.complete(status());
    await tester.pump();
    expect(find.textContaining('Verified server status:'), findsNothing);
    await tester.tap(check);
    await tester.pump();
    expect(replacement.calls, 1);
    await tester.pumpWidget(const SizedBox());
    replacement.pending.complete(status());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'source removal to null discards pending status and hides check',
    (tester) async {
      final source = Source();
      final c = await mount(tester, source: source);
      await tester.tap(check);
      await tester.pump();
      expect(source.calls, 1);
      c.updateOverrides([
        restaurantsPlanStatusSourceProvider.overrideWithValue(null),
      ]);
      await tester.pump();
      expect(check, findsNothing);
      expect(find.textContaining('not configured'), findsOneWidget);
      source.pending.complete(status());
      await tester.pump();
      expect(find.textContaining('Verified server status:'), findsNothing);
      expect(find.textContaining('not configured'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('same ID new session discards previous session response', (
    tester,
  ) async {
    final source = Source();
    final c = await mount(tester, source: source);
    final previous = c.read(currentUserProvider)!;
    await tester.tap(check);
    await tester.pump();
    final next = actor('owner', previous.id);
    expect(identical(next, previous), isFalse);
    c.read(currentUserProvider.notifier).state = next;
    source.pending.complete(status());
    await tester.pump();
    expect(find.textContaining('Verified server status:'), findsNothing);
    expect(find.text('Online status has not been checked.'), findsOneWidget);
    expect(source.calls, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('foreign-product response fails closed without plan label', (
    tester,
  ) async {
    final source = Source();
    await mount(tester, source: source);
    await tester.tap(check);
    await tester.pump();
    source.pending.complete(status(product: 'pos'));
    await tester.pump();
    expect(
      find.textContaining('Status expired or unavailable'),
      findsOneWidget,
    );
    expect(find.textContaining('Verified server status:'), findsNothing);
  });
  testWidgets('invalid result and timeout stay offline', (tester) async {
    final source = Source();
    await mount(tester, source: source);
    await tester.tap(check);
    await tester.pump(const Duration(seconds: 16));
    expect(
      find.textContaining('Status expired or unavailable'),
      findsOneWidget,
    );
    source.pending.complete(status(product: 'pos'));
    await tester.pump();
    expect(find.textContaining('Verified server status:'), findsNothing);
  });
  testWidgets('free server result and narrow Arabic 2x no overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = Source();
    await mount(tester, source: source, ar: true);
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pump();
    source.pending.complete(status(paid: false));
    await tester.pump();
    expect(
      find.text('لا توجد خطة نشطة عبر الإنترنت حسب الخادم.'),
      findsOneWidget,
    );
    expect(find.text('خطط كهف للمطاعم'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
