import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/dashboard/setup_checklist.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _NoNetwork extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Local setup progress must not open a network client');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform previousPaths;
  HttpOverrides? previousNetwork;
  late _NoNetwork network;
  late ProviderContainer container;
  late UserSession owner;
  late ShopProfile cachedBeforeSetup;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('name_only_setup_');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    previousNetwork = HttpOverrides.current;
    network = _NoNetwork();
    HttpOverrides.global = network;
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    container = ProviderContainer();
    // Match actual startup: shop data may have loaded before first-run setup
    // removes the factory sample phone. The persisted profile has no phone.
    cachedBeforeSetup = await container.read(shopProfileProvider.future);
    expect(cachedBeforeSetup.phone?.trim().isNotEmpty, isTrue);
    owner = await container
        .read(authServiceProvider)
        .completeFirstRunSetup(
          displayName: 'Fictional owner',
          username: 'fictional_owner',
          password: '',
          shopName: 'Fictional named business',
          signInMode: 'open',
        );
    container.read(currentUserProvider.notifier).state = owner;
  });
  tearDown(() async {
    container.dispose();
    await AppDatabase.instance.close();
    HttpOverrides.global = previousNetwork;
    PathProviderPlatform.instance = previousPaths;
    await directory.delete(recursive: true);
    expect(network.attempts, 0);
  });
  Future<String> protectedFingerprint() async {
    final tables = <String, Object?>{};
    for (final table in ['users', 'orders', 'shop_profile']) {
      tables[table] = await AppDatabase.instance.db.query(table, orderBy: 'id');
    }
    return sha256.convert(utf8.encode(jsonEncode(tables))).toString();
  }

  Future<void> mount(WidgetTester tester, String language) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const Scaffold(
            body: SingleChildScrollView(child: SetupChecklist()),
          ),
        ),
      ),
    );
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
      if (find.byType(ListTile).evaluate().length ==
          (PosProductBoundary.legacyShopsEnabled ? 6 : 5)) {
        break;
      }
    }
    expect(
      find.byType(ListTile),
      findsNWidgets(PosProductBoundary.legacyShopsEnabled ? 6 : 5),
    );
    expect(tester.takeException(), isNull);
  }

  void check(WidgetTester tester, String language, {required bool named}) {
    final t = AppLocalizations(Locale(language));
    final tile = tester.widget<ListTile>(
      find.ancestor(
        of: find.text(t.tr('setupStep_shop')),
        matching: find.byType(ListTile),
      ),
    );
    expect(
      (tile.leading as Icon).icon,
      named ? Icons.check_circle : Icons.radio_button_unchecked,
    );
    expect(
      find.text(
        t
            .tr('setupProgress')
            .replaceAll('{done}', named ? '1' : '0')
            .replaceAll(
              '{total}',
              PosProductBoundary.legacyShopsEnabled ? '6' : '5',
            ),
      ),
      findsOneWidget,
    );
    if (!named) expect(find.text(t.tr('setupStep_shopBody')), findsOneWidget);
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      '$language name-only first-use progress stays complete after a real database restart and cold providers',
      (tester) async {
        final before = await tester.runAsync(protectedFingerprint);
        await mount(tester, language);
        check(tester, language, named: true);
        expect(
          container.read(shopProfileProvider).valueOrNull,
          cachedBeforeSetup,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await tester.runAsync(() async {
          await AppDatabase.instance.close();
          await AppDatabase.instance.init();
        });
        container = ProviderContainer();
        container.read(currentUserProvider.notifier).state = owner;
        final persisted = await tester.runAsync(
          () => container.read(shopProfileProvider.future),
        );
        expect(persisted!.name, 'Fictional named business');
        expect(persisted.phone, isNull);
        await mount(tester, language);
        check(tester, language, named: true);
        expect(await tester.runAsync(protectedFingerprint), before);
        expect(network.attempts, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
    testWidgets(
      '$language an empty saved name remains incomplete even when an optional phone exists',
      (tester) async {
        await tester.runAsync(
          () => AppDatabase.instance.db.update('shop_profile', {
            'name': '  ',
            'phone': 'fictional optional phone',
          }, where: 'id = 1'),
        );
        // This case reads the saved blank profile from a cold container;
        // the named-profile test above independently exercises the warm cache.
        container.dispose();
        container = ProviderContainer();
        container.read(currentUserProvider.notifier).state = owner;
        final before = await tester.runAsync(protectedFingerprint);
        await mount(tester, language);
        check(tester, language, named: false);
        expect(await tester.runAsync(protectedFingerprint), before);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
