import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/disposition_review_service.dart';
import 'package:cave_restaurants/features/restaurant/disposition_review_screen.dart';

class FakeReviews implements DispositionReviewService {
  final calls = <String>[];
  Completer<void>? pending;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  Future<List<Map<String, Object?>>> items(int actorId) async => [
    {'id': 1, 'order_id': 2, 'product_name': 'Meal', 'qty': 2},
  ];
  @override
  Future<List<Map<String, Object?>>> history(int actorId) async => [];
  @override
  Future<void> record({
    required String operationKey,
    required int actorId,
    required int orderId,
    required int itemId,
    required String preparation,
    required String decision,
    required String reason,
  }) async {
    calls.add(operationKey);
    await pending?.future;
  }
}

const manager = UserSession(
  id: 1,
  username: 'm',
  displayName: 'M',
  role: 'manager',
);
void main() {
  Future<ProviderContainer> show(
    WidgetTester t,
    FakeReviews service, {
    bool arabic = false,
  }) async {
    final c = ProviderContainer(
      overrides: [dispositionReviewServiceProvider.overrideWithValue(service)],
    );
    c.read(currentUserProvider.notifier).state = manager;
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          locale: arabic ? const Locale('ar') : const Locale('en'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(arabic ? 2 : 1)),
                child: child!,
              ),
          home: const Scaffold(body: DispositionReviewScreen()),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  testWidgets(
    'cancel produces no review; double submit remains single-flight',
    (t) async {
      final f = FakeReviews();
      await show(t, f);
      await t.tap(find.text('Meal × 2'));
      await t.pumpAndSettle();
      expect(find.text('Unknown'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(f.calls, isEmpty);
      await t.tap(find.text('Meal × 2'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Observed only');
      f.pending = Completer<void>();
      await t.tap(find.text('Save review'));
      await t.pump();
      await t.tap(find.text('Save review'));
      await t.pump();
      expect(f.calls.length, 1);
      f.pending!.complete();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
  testWidgets('same id replacement session hides dialog and cannot submit', (
    t,
  ) async {
    final f = FakeReviews();
    final c = await show(t, f);
    await t.tap(find.text('Meal × 2'));
    await t.pumpAndSettle();
    c.read(currentUserProvider.notifier).state = UserSession(
      id: 1,
      username: 'm',
      displayName: 'New session',
      role: 'manager',
    );
    await t.pumpAndSettle();
    expect(find.text('Session changed'), findsOneWidget);
    expect(find.text('Save review'), findsNothing);
    expect(f.calls, isEmpty);
    expect(find.text('Meal × 2'), findsNothing);
  });
  testWidgets('Arabic narrow large-text review dialog stays usable', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await show(t, FakeReviews(), arabic: true);
    await t.scrollUntilVisible(find.text('Meal × 2'), 200);
    await t.ensureVisible(find.text('Meal × 2'));
    await t.pumpAndSettle();
    await t.tap(find.text('Meal × 2'));
    await t.pumpAndSettle();
    expect(find.text('غير معروف'), findsOneWidget);
    expect(
      Directionality.of(t.element(find.text('غير معروف'))),
      TextDirection.rtl,
    );
    expect(t.takeException(), isNull);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
