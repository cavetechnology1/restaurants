import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:cave_restaurants/features/restaurant/table_session.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/ingredient_checkout_mode.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_cashier_bridge.dart';
import 'package:cave_restaurants/features/restaurant/ingredient_checkout_settings_screen.dart';

class FakeMode implements IngredientCheckoutMode {
  bool saved = false, pending = false, failRead = false;
  int reads = 0, writes = 0;
  Completer<void>? hold;
  final actors = <int>[];
  @override
  Database get db => throw UnsupportedError('No real database');
  @override
  Future<bool> requested() async {
    reads++;
    if (failRead) throw StateError('fake');
    return saved;
  }

  @override
  Future<bool> hasUnresolved({DatabaseExecutor? executor}) async => pending;
  @override
  Future<void> setRequested({
    required int actorId,
    required bool enabled,
  }) async {
    writes++;
    actors.add(actorId);
    await hold?.future;
    if (pending) throw StateError('UNRESOLVED_CHECKOUT_MODE_CHANGE');
    saved = enabled;
  }
}

UserSession actor(String role, [int id = 1]) =>
    UserSession(id: id, username: role, displayName: role, role: role);
Future<void> drain(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  final change = find.byKey(const Key('change-checkout-preference'));
  final confirm = find.byKey(const Key('confirm-checkout-preference'));
  Future<ProviderContainer> mount(
    WidgetTester tester,
    FakeMode mode, {
    String role = 'manager',
    bool available = false,
    bool arabic = false,
  }) async {
    final c = ProviderContainer(
      overrides: [
        ingredientCheckoutModeServiceProvider.overrideWithValue(mode),
        ingredientCashierCapabilityProvider.overrideWithValue(available),
        ingredientCashierRequestedProvider.overrideWith(
          (ref) => mode.requested(),
        ),
      ],
    );
    c.read(currentUserProvider.notifier).state = actor(role);
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          locale: Locale(arabic ? 'ar' : 'en'),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(body: IngredientCheckoutSettingsScreen()),
        ),
      ),
    );
    await drain(tester);
    return c;
  }

  testWidgets(
    'saved owner request persists but unavailable build never activates',
    (t) async {
      final mode = FakeMode()..saved = true;
      final c = await mount(t, mode, role: 'owner');
      expect(find.text('Saved request: ON'), findsOneWidget);
      expect(find.text('Build availability: not enabled'), findsOneWidget);
      expect(c.read(ingredientCashierEnabledProvider), false);
      await t.tap(change);
      await drain(t);
      await t.tap(confirm);
      await drain(t);
      expect(mode.saved, false);
      expect(mode.actors, [1]);
      expect(c.read(ingredientCashierEnabledProvider), false);
    },
  );
  testWidgets('cancel changes nothing and rapid clicks persist one intent', (
    t,
  ) async {
    final mode = FakeMode();
    final c = await mount(t, mode, available: true);
    await t.tap(change);
    await drain(t);
    await t.tap(find.text('Cancel'));
    await drain(t);
    expect(mode.writes, 0);
    expect(mode.saved, false);
    mode.hold = Completer<void>();
    await t.tap(change);
    await drain(t);
    await t.tap(confirm);
    await t.pump();
    expect(mode.writes, 1);
    expect(c.read(tableCheckoutBusyProvider), true);
    expect(t.widget<FilledButton>(change).onPressed, isNull);
    await t.tap(change);
    await t.pump();
    expect(mode.writes, 1);
    mode.hold!.complete();
    await drain(t);
    expect(c.read(tableCheckoutBusyProvider), false);
    expect(mode.saved, true);
    expect(find.text('Saved request: ON'), findsOneWidget);
  });
  testWidgets('unavailable build cannot save a latent ON request', (t) async {
    final mode = FakeMode();
    final c = await mount(t, mode);
    expect(t.widget<FilledButton>(change).onPressed, isNull);
    expect(mode.saved, false);
    expect(mode.writes, 0);
    expect(c.read(ingredientCashierEnabledProvider), false);
  });
  testWidgets('cashier cannot read or alter mode', (t) async {
    final mode = FakeMode();
    await mount(t, mode, role: 'cashier');
    expect(find.text('Owner or manager access required'), findsOneWidget);
    expect(change, findsNothing);
    expect(mode.reads, 0);
    expect(mode.writes, 0);
  });
  testWidgets(
    'changed session during confirmation cannot save old actor intent',
    (t) async {
      final mode = FakeMode();
      final c = await mount(t, mode, available: true);
      await t.tap(change);
      await drain(t);
      c.read(currentUserProvider.notifier).state = actor('manager', 2);
      await drain(t);
      expect(confirm, findsNothing);
      expect(
        find.text('Session changed. Close and review again.'),
        findsOneWidget,
      );
      await t.tap(find.text('Close'));
      await drain(t);
      expect(mode.writes, 0);
      expect(mode.saved, false);
    },
  );
  for (final saved in [false, true]) {
    testWidgets(
      'unresolved blocks toggle with saved=$saved but keeps recovery accessible',
      (t) async {
        final mode =
            FakeMode()
              ..saved = saved
              ..pending = true;
        await mount(t, mode);
        expect(t.widget<FilledButton>(change).onPressed, isNull);
        expect(
          t
              .widget<OutlinedButton>(
                find.byKey(const Key('open-checkout-recovery')),
              )
              .onPressed,
          isNotNull,
        );
        expect(
          find.textContaining('Mode changes are blocked even when OFF'),
          findsOneWidget,
        );
        expect(mode.writes, 0);
        expect(mode.saved, saved);
      },
    );
  }
  testWidgets('unverified saved state fails closed', (t) async {
    final mode = FakeMode()..failRead = true;
    await mount(t, mode);
    expect(
      find.text('Unable to verify saved state. Changes remain blocked.'),
      findsOneWidget,
    );
    expect(t.widget<FilledButton>(change).onPressed, isNull);
    expect(mode.writes, 0);
  });
  testWidgets(
    'active ordinary checkout blocks mode toggle before journal exists',
    (t) async {
      final mode = FakeMode();
      final c = await mount(t, mode, available: true);
      c.read(tableCheckoutBusyProvider.notifier).state = true;
      await drain(t);
      expect(t.widget<FilledButton>(change).onPressed, isNull);
      expect(mode.writes, 0);
    },
  );
  testWidgets(
    'checkout beginning during confirmation prevents saving preference',
    (t) async {
      final mode = FakeMode();
      final c = await mount(t, mode, available: true);
      await t.tap(change);
      await drain(t);
      c.read(tableCheckoutBusyProvider.notifier).state = true;
      await drain(t);
      expect(t.widget<FilledButton>(confirm).onPressed, isNull);
      await t.tap(find.text('Cancel'));
      await drain(t);
      expect(mode.writes, 0);
      expect(mode.saved, false);
    },
  );
  testWidgets(
    'manager preference Arabic narrow 2x screen and confirmation stay usable',
    (t) async {
      await t.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final mode = FakeMode();
      await mount(t, mode, available: true, arabic: true);
      expect(t.takeException(), isNull);
      await t.scrollUntilVisible(
        change,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await t.ensureVisible(change);
      await drain(t);
      expect(change.hitTestable(), findsOneWidget);
      await t.tap(change);
      await drain(t);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        Directionality.of(t.element(find.byType(AlertDialog))),
        TextDirection.rtl,
      );
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.text('إلغاء'));
      await drain(t);
      await t.tap(find.text('إلغاء'));
      await drain(t);
      expect(mode.writes, 0);
      expect(t.takeException(), isNull);
    },
  );
  for (final leaveScreen in [false, true]) {
    testWidgets(
      'successful delayed save refreshes effective mode after ${leaveScreen ? 'navigation' : 'actor change'}',
      (t) async {
        final mode = FakeMode()..hold = Completer<void>();
        final c = await mount(t, mode, available: true);
        expect(await c.read(ingredientCashierRequestedProvider.future), false);
        expect(c.read(ingredientCashierEnabledProvider), false);
        await t.tap(change);
        await drain(t);
        await t.tap(confirm);
        await drain(t);
        expect(mode.writes, 1);
        expect(c.read(tableCheckoutBusyProvider), true);
        if (leaveScreen) {
          await t.pumpWidget(
            UncontrolledProviderScope(
              container: c,
              child: const MaterialApp(home: SizedBox()),
            ),
          );
        } else {
          c.read(currentUserProvider.notifier).state = actor('manager', 2);
        }
        await drain(t);
        mode.hold!.complete();
        await drain(t);
        expect(mode.saved, true);
        expect(await c.read(ingredientCashierRequestedProvider.future), true);
        expect(c.read(ingredientCashierEnabledProvider), true);
        expect(c.read(tableCheckoutBusyProvider), false);
        expect(t.takeException(), isNull);
      },
    );
  }
}
