import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:printing/printing.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/shared/premium_feature.dart';
import 'package:cave_restaurants/features/settings/widgets/hardware_tab.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = UserSession(
    id: 1,
    username: 'fictional',
    displayName: 'Fictional owner',
    role: 'owner',
  );
  Widget host(
    Widget child,
    String language, {
    List<Override> overrides = const [],
    void Function(RouteSettings)? navigation,
  }) => ProviderScope(
    overrides: [currentUserProvider.overrideWith((ref) => owner), ...overrides],
    child: MaterialApp(
      locale: Locale(language),
      supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      onGenerateRoute: (settings) {
        navigation?.call(settings);
        return MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('destination')),
        );
      },
      home: Scaffold(body: child),
    ),
  );

  for (final language in ['en', 'ar']) {
    testWidgets(
      'unavailable optional feature $language uses only the current edition and preserves explicit legacy navigation',
      (tester) async {
        RouteSettings? destination;
        await tester.pumpWidget(
          host(
            const PremiumFeature(
              feature: 'CUSTOMER_DISPLAY',
              child: Text('feature content'),
            ),
            language,
            overrides: [
              premiumFeatureAvailableProvider(
                'CUSTOMER_DISPLAY',
              ).overrideWith((ref) => false),
            ],
            navigation: (route) => destination = route,
          ),
        );
        await tester.pumpAndSettle();
        final t = AppLocalizations.of(
          tester.element(find.byType(PremiumFeature)),
        );
        final title =
            PosProductBoundary.legacyShopsEnabled
                ? 'premiumTitle'
                : 'independentFeatureUnavailableTitle';
        final body =
            PosProductBoundary.legacyShopsEnabled
                ? 'premiumCustomerDisplayBody'
                : 'independentFeatureUnavailableBody';
        expect(t.tr(title), isNot(title));
        expect(t.tr(body), isNot(body));
        expect(find.text(t.tr(title)), findsOneWidget);
        expect(find.text(t.tr(body)), findsOneWidget);
        expect(find.text('feature content'), findsNothing);
        if (PosProductBoundary.legacyShopsEnabled) {
          await tester.tap(find.text(t.tr('premiumViewPlans')));
          await tester.pumpAndSettle();
          expect(destination?.name, '/settings');
          expect(destination?.arguments, 'subscription');
        } else {
          expect(find.text(t.tr('premiumTitle')), findsNothing);
          expect(find.text(t.tr('premiumCustomerDisplayBody')), findsNothing);
          expect(find.byType(FilledButton), findsNothing);
          expect(destination, isNull);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'hardware $language shows local configuration and kitchen selectors without a remote activation promise',
      (tester) async {
        late Directory directory;
        final calls = <String>[];
        final printing = const MethodChannel('net.nfet.printing');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(printing, (call) async {
              calls.add(call.method);
              if (call.method == 'listPrinters') {
                return [
                  const Printer(
                    url: 'fictional-local-queue',
                    name: 'Fictional printer',
                  ).toMap(),
                ];
              }
              throw StateError('Unexpected physical output request');
            });
        await tester.runAsync(() async {
          directory = await Directory.systemTemp.createTemp(
            'fictional-hardware-copy-',
          );
          PathProviderPlatform.instance = _Paths(directory.path);
          await AppDatabase.instance.init();
          await PreferencesService().ensureTable();
        });
        final before = await tester.runAsync(
          () => AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
        );
        try {
          await tester.pumpWidget(
            host(
              const HardwareTab(),
              language,
              overrides: [
                shopProfileProvider.overrideWith(
                  (ref) async => const ShopProfile(
                    name: 'Fictional shop',
                    baseCurrency: 'USD',
                  ),
                ),
              ],
            ),
          );
          for (var i = 0; i < 100; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
            if (calls.length == 1 &&
                find.byType(CircularProgressIndicator).evaluate().isEmpty) {
              break;
            }
          }
          await tester.pumpAndSettle();
          final t = AppLocalizations.of(
            tester.element(find.byType(HardwareTab)),
          );
          final description =
              PosProductBoundary.legacyShopsEnabled
                  ? 'scaleBarcodeConfigDesc'
                  : 'scaleBarcodeLocalConfigDesc';
          expect(t.tr(description), isNot(description));
          expect(find.text(t.tr(description)), findsOneWidget);
          expect(find.text(t.tr('scaleBarcodeNotConfigured')), findsOneWidget);
          expect(find.text(t.tr('kitchenPrinter')), findsOneWidget);
          expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
          if (PosProductBoundary.legacyShopsEnabled) {
            expect(find.text(t.tr('printStation')), findsOneWidget);
          } else {
            expect(find.text(t.tr('scaleBarcodeConfigDesc')), findsNothing);
            expect(find.text(t.tr('printStation')), findsNothing);
            expect(find.text(t.tr('printStationShopOff')), findsNothing);
            expect(find.text(t.tr('restaurantLocked')), findsNothing);
          }
          expect(calls, ['listPrinters']);
          expect(tester.takeException(), isNull);
          expect(
            await tester.runAsync(
              () =>
                  AppDatabase.instance.db.query('app_settings', orderBy: 'key'),
            ),
            before,
          );
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(printing, null);
          await tester.runAsync(() async {
            await AppDatabase.instance.close();
            await directory.delete(recursive: true);
          });
        }
      },
    );
  }

  testWidgets(
    'an existing available local feature still renders its original child',
    (tester) async {
      await tester.pumpWidget(
        host(
          const PremiumFeature(
            feature: 'EXPORT',
            child: Text('local feature content'),
          ),
          'en',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('local feature content'), findsOneWidget);
      expect(find.byIcon(Icons.workspace_premium_outlined), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
