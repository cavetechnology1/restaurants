// Real Restaurants link-provider policy keeps the local form editable, even
// with retained Shops state. No bypass of that guard in provider overrides.
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/shop_service.dart';
import 'package:cave_restaurants/core/services/whish_settings.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/features/settings/widgets/shop_page.dart';

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw const SocketException('synthetic offline');
  }
}

class _FakeShopService extends ShopService {
  _FakeShopService(this.profile);
  ShopProfile profile;
  int writes = 0;
  @override
  Future<ShopProfile> getProfile() async => profile;
  @override
  Future<void> updateProfile(ShopProfile value) async {
    writes++;
    profile = value;
  }
}

class _Cloud extends CloudSyncService {
  _Cloud(this.retained);
  final bool retained;
  int reads = 0, discoveries = 0, syncs = 0;
  @override
  Future<String?> getLinkedEmail() async =>
      retained ? 'owner@example.test' : null;
  @override
  Future<String?> getLinkedShopId() async {
    reads++;
    return retained ? 'retired-shop' : null;
  }

  @override
  Future<String?> getLinkedShopName() async => 'Retired remote shop';
  @override
  Future<CloudSyncLinkResult> discoverShopsForSignedInAccount() async {
    discoveries++;
    throw StateError('Retired discovery must not run');
  }

  @override
  Future<CloudSyncResult> syncShopProfile() async {
    syncs++;
    throw StateError('Retired refresh must not run');
  }
}

const _profile = ShopProfile(
  name: 'Corner Restaurant',
  nameAr: 'مطعم الزاوية',
  address: 'Hamra',
  phone: '+961 70 123 456',
  taxId: '123',
  baseCurrency: 'LBP',
  receiptFooter: 'Thanks!',
  trackStock: true,
);

void main() {
  for (final locale in ['en', 'ar']) {
    for (final retained in [false, true]) {
      testWidgets(
        'offline local profile stays editable and isolated ($locale, retained=$retained)',
        (tester) async {
          final shops = _FakeShopService(_profile), cloud = _Cloud(retained);
          final network = _NoNetwork(), oldNetwork = HttpOverrides.current;
          HttpOverrides.global = network;
          final container = ProviderContainer(
            overrides: [
              shopServiceProvider.overrideWithValue(shops),
              cloudSyncServiceProvider.overrideWithValue(cloud),
              whishSettingsProvider.overrideWith(
                (_) async => const WhishSettings(
                  enabled: true,
                  phone: '+961 70 123 456',
                ),
              ),
              currentUserProvider.overrideWith(
                (_) => const UserSession(
                  id: 1,
                  username: 'owner',
                  displayName: 'Owner',
                  role: 'owner',
                ),
              ),
              isOnlineProvider.overrideWith((_) => Stream.value(false)),
            ],
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            container.dispose();
            await tester.binding.setSurfaceSize(null);
            HttpOverrides.global = oldNetwork;
            expect(network.calls, 0);
          });
          await tester.binding.setSurfaceSize(const Size(1000, 1400));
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
                home: const Scaffold(body: ShopPage()),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final t = AppLocalizations.of(tester.element(find.byType(ShopPage)));
          expect(
            await container.read(cloudSyncLinkedShopIdProvider.future),
            isNull,
          );
          expect(
            cloud.reads,
            0,
            reason:
                'Retired links are suppressed by the actual product provider.',
          );
          expect(find.text(t.tr('shopDetailsTitle')), findsOneWidget);
          expect(find.text(t.tr('shopChooseOrCreate')), findsNothing);
          expect(find.text(t.tr('manageOnlineShop')), findsNothing);
          expect(find.text(t.tr('shopEditNeedsInternet')), findsNothing);
          expect(find.byType(TextField), findsWidgets);
          final edited = locale == 'ar' ? 'مطعم جديد' : 'Updated Restaurant';
          await tester.enterText(
            find.widgetWithText(TextField, 'Corner Restaurant'),
            edited,
          );
          await tester.tap(find.text(t.tr('saveShopProfile')));
          await tester.pumpAndSettle();
          expect(shops.writes, 1);
          expect(shops.profile.name, edited);
          expect(shops.profile.nameAr, _profile.nameAr);
          expect(shops.profile.address, _profile.address);
          expect(shops.profile.phone, _profile.phone);
          expect(shops.profile.taxId, _profile.taxId);
          expect(shops.profile.baseCurrency, _profile.baseCurrency);
          expect(shops.profile.receiptFooter, _profile.receiptFooter);
          expect(shops.profile.trackStock, _profile.trackStock);
          expect(shops.profile.scaleBarcodeConfig, _profile.scaleBarcodeConfig);
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
          await tester.pumpAndSettle();
          expect(cloud.discoveries, 0);
          expect(cloud.syncs, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
