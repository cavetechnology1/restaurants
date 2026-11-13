// Settings > Shop with providers overridden (no database/network): one
// shop either way. Not connected, it's edited here, offline, and saving
// keeps what the form doesn't show. Connected but offline, it's shown
// read-only with a "needs internet" note.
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

class _FakeShopService extends ShopService {
  _FakeShopService(this.profile);
  ShopProfile profile;

  @override
  Future<ShopProfile> getProfile() async => profile;

  @override
  Future<void> updateProfile(ShopProfile profile) async =>
      this.profile = profile;
}

class _Cloud extends CloudSyncService {
  @override
  Future<CloudSyncLinkResult> discoverShopsForSignedInAccount() async =>
      const CloudSyncLinkResult(
        success: true,
        shops: [
          CloudSyncShop(
            shopId: 'one',
            name: 'Cedar Pharmacy',
            logoUrl: 'https://example.test/cedar.png',
          ),
          CloudSyncShop(shopId: 'two', name: 'Corner Shop'),
        ],
      );
}

const _profile = ShopProfile(
  name: 'Corner Shop',
  address: 'Hamra',
  phone: '+961 70 123 456',
  taxId: '123',
  baseCurrency: 'LBP',
  receiptFooter: 'Thanks!',
  trackStock: true,
);

Widget _host(
  _FakeShopService shops, {
  String? email,
  String? shopId,
  bool online = true,
  String locale = 'en',
}) {
  return ProviderScope(
    overrides: [
      shopServiceProvider.overrideWithValue(shops),
      cloudSyncServiceProvider.overrideWithValue(_Cloud()),
      whishSettingsProvider.overrideWith(
        (ref) async =>
            const WhishSettings(enabled: true, phone: '+961 70 123 456'),
      ),
      currentUserProvider.overrideWith(
        (ref) => const UserSession(
          id: 1,
          username: 'owner',
          displayName: 'Owner',
          role: 'owner',
        ),
      ),
      cloudSyncLinkedEmailProvider.overrideWith((_) async => email),
      cloudSyncLinkedShopIdProvider.overrideWith((_) async => shopId),
      cloudSyncLinkedShopNameProvider.overrideWith((_) async => 'Corner Shop'),
      isOnlineProvider.overrideWith((_) => Stream.value(online)),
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
      home: const Scaffold(body: ShopPage()),
    ),
  );
}

void main() {
  for (final locale in ['en', 'ar']) {
    testWidgets(
      'Cave shops show their logos and local details remain separate ($locale)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1000, 1400));
        await tester.pumpWidget(
          _host(
            _FakeShopService(_profile),
            email: 'owner@example.test',
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final t = AppLocalizations.of(tester.element(find.byType(ShopPage)));
        expect(
          find.text(locale == 'en' ? 'Cave Shops' : 'متاجر كهف'),
          findsOneWidget,
        );
        expect(
          find.text(
            locale == 'en' ? 'Local Shop Details' : 'تفاصيل المتجر المحلي',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(t.tr('shopChooseOrCreate')));
        await tester.pumpAndSettle();
        expect(find.text('Cedar Pharmacy'), findsOneWidget);
        expect(find.widgetWithText(ListTile, 'Corner Shop'), findsOneWidget);
        final image = tester.widget<Image>(find.byType(Image).first);
        expect((image.image as NetworkImage).url, contains('cedar.png'));
        expect(image.errorBuilder, isNotNull);
        expect(find.text('CO'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.setSurfaceSize(null);
      },
    );
  }
  testWidgets('not connected: edited here, and saving keeps hidden settings', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    final shops = _FakeShopService(_profile);
    await tester.pumpWidget(_host(shops));
    await tester.pumpAndSettle();

    expect(find.text('This computer only'), findsOneWidget);
    expect(find.text('Go to Account'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Corner Shop'),
      'Corner Shop 2',
    );
    await tester.tap(find.text('Save Shop Profile'));
    await tester.pumpAndSettle();

    expect(shops.profile.name, 'Corner Shop 2');
    expect(shops.profile.baseCurrency, 'LBP');
    expect(shops.profile.receiptFooter, 'Thanks!');
    expect(shops.profile.trackStock, isTrue);
    expect(shops.profile.phone, '+961 70 123 456');
  });

  testWidgets('connected but offline: read-only with a needs-internet note', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    await tester.pumpWidget(
      _host(
        _FakeShopService(_profile),
        email: 'rita@example.com',
        shopId: 'shop1',
        online: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Connected'), findsOneWidget);
    expect(
      find.textContaining('Editing your shop needs the internet'),
      findsOneWidget,
    );
    expect(find.text('Corner Shop'), findsWidgets);
    expect(find.byType(TextField), findsNothing);
  });
}
