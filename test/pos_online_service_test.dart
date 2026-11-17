import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/pos_online_service.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/restaurant/restaurant_service_map.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_accounts_connection_card.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_commercial_status_card.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_plan_journey_card.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_workspace_card.dart';
import 'package:cave_restaurants/features/settings/widgets/restaurants_plan_status_card.dart';
import 'package:cave_restaurants/features/settings/widgets/pos_services_page.dart';
import 'package:cave_restaurants/features/settings/settings_screen.dart';

void main() {
  test(
    'unprovisioned POS cannot enable online capabilities or call HTTP',
    () async {
      var requests = 0;
      await http.runWithClient(
        () async {
          final status = await const UnavailablePosOnlineService().status();
          expect(status.productId, 'cave-restaurants');
          expect(status.planId, 'free_offline');
          expect(status.requiresAccount, isFalse);
          expect(status.requiresShop, isFalse);
          expect(status.accountsAvailable, isFalse);
          expect(status.plansAvailable, isFalse);
        },
        () => MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      expect(requests, 0);
      expect(
        resolveSettingsPage(SettingsPages.posServices).page,
        SettingsPages.posServices,
      );
    },
  );

  for (final language in ['en', 'ar']) {
    testWidgets(
      'POS availability page is readable at narrow width ($language)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentUserProvider.overrideWith(
                (ref) => const UserSession(
                  id: 1,
                  username: 'fake-owner',
                  displayName: 'Fake owner',
                  role: 'owner',
                ),
              ),
              restaurantServiceSnapshotLoaderProvider.overrideWithValue((
                actor,
              ) async {
                expect(actor, 1);
                return const RestaurantServiceSnapshot({}, false);
              }),
              restaurantChefWindowSupportedProvider.overrideWithValue(false),
              restaurantServiceIngredientCapabilityProvider.overrideWithValue(
                false,
              ),
            ],
            child: MaterialApp(
              locale: Locale(language),
              supportedLocales: supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: const Scaffold(body: PosServicesPage()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // Service map, local operation, account information, Restaurants plan,
        // Cloud status and the unconfigured Cloud journey retain six sections.
        expect(find.byType(Card), findsNWidgets(6));
        expect(find.byKey(const Key('restaurant-service-map')), findsOneWidget);
        expect(find.byType(RestaurantsPlanStatusCard), findsOneWidget);
        expect(find.byType(CloudCommercialStatusCard), findsOneWidget);
        expect(find.byType(CloudAccountsConnectionCard), findsOneWidget);
        expect(find.byType(CloudPlanJourneyCard), findsOneWidget);
        expect(find.byType(CloudWorkspaceCard), findsNothing);
        final commercial = tester.widget<CloudCommercialStatusCard>(
          find.byType(CloudCommercialStatusCard),
        );
        expect(commercial.client, isNull);
        expect(commercial.binding, isNull);
        expect(commercial.sessionKey, isNull);
        expect(
          tester
              .widget<CloudAccountsConnectionCard>(
                find.byType(CloudAccountsConnectionCard),
              )
              .access,
          isNull,
        );
        expect(
          tester
              .widget<CloudPlanJourneyCard>(find.byType(CloudPlanJourneyCard))
              .journey,
          isNull,
        );
        final context = tester.element(find.byType(PosServicesPage));
        expect(
          ProviderScope.containerOf(
            context,
          ).read(restaurantsPlanStatusSourceProvider),
          isNull,
        );
        final t = AppLocalizations.of(context);
        expect(find.text(t.tr('posOfflineTitle')), findsOneWidget);
        expect(find.text(t.tr('posOfflineBody')), findsOneWidget);
        expect(find.text(t.tr('posAccountsPending')), findsOneWidget);
        expect(
          find.text(
            language == 'ar'
                ? 'مجاني دون اتصال • لا يتطلب حساب كهف'
                : 'Free offline • No Cave account required',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('cloud-account-action')), findsNothing);
        expect(find.byKey(const Key('cloud-check-status')), findsNothing);
        expect(
          find.descendant(
            of: find.byType(CloudAccountsConnectionCard),
            matching: find.byType(OutlinedButton),
          ),
          findsNothing,
        );
        // The only outlined actions navigate to local kitchen/printer screens.
        expect(find.byType(OutlinedButton), findsNWidgets(2));
        expect(find.byKey(const Key('service-map-board')), findsOneWidget);
        expect(find.byKey(const Key('service-map-printers')), findsOneWidget);
        expect(
          find.text(
            language == 'ar' ? 'خطط كهف للمطاعم' : 'Cave Restaurants plans',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('restaurants-check-plan')), findsNothing);
        expect(
          Directionality.of(tester.element(find.byType(PosServicesPage))),
          language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(find.byType(ElevatedButton), findsNothing);
        expect(find.byType(TextField), findsNothing);
      },
    );
  }
}
