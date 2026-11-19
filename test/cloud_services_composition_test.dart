import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'package:cave_restaurants/features/restaurant/restaurant_service_map.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_commercial_status_card.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_workspace_card.dart';
import 'package:cave_restaurants/features/settings/widgets/pos_services_page.dart';
import 'package:cave_restaurants/features/settings/widgets/restaurants_plan_status_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class NoHttp extends http.BaseClient {
  int sends = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends++;
    throw StateError('No initial Cloud request');
  }
}

void main() {
  for (final locale in ['en', 'ar']) {
    testWidgets(
      'configured $locale services retain local Restaurant map and current Cloud workspace without contradictory stubs or IO',
      (tester) async {
        final client = NoHttp();
        var directories = 0;
        final runtime = CloudNativeRuntime(
          product: 'restaurants',
          httpClient: client,
          supportDirectory: () async {
            directories++;
            throw StateError('No initial disk IO');
          },
        );
        final scope = ProviderContainer(
          overrides: [
            restaurantServiceSnapshotLoaderProvider.overrideWithValue(
              (_) async => const RestaurantServiceSnapshot({}, false),
            ),
            restaurantChefWindowSupportedProvider.overrideWithValue(false),
            restaurantServiceIngredientCapabilityProvider.overrideWithValue(
              false,
            ),
          ],
        );
        scope.read(currentUserProvider.notifier).state = const UserSession(
          id: 1,
          username: 'fictional',
          displayName: 'Fictional owner',
          role: 'owner',
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          scope.dispose();
          runtime.dispose();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MaterialApp(
              locale: Locale(locale),
              supportedLocales: const [Locale('en'), Locale('ar')],
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: Scaffold(
                body: PosServicesPage(
                  cloudWorkspace: runtime.access,
                  openCloudCheckout: runtime.openCheckout,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(RestaurantServiceMap), findsOneWidget);
        expect(find.byType(CloudWorkspaceCard), findsOneWidget);
        expect(find.byType(RestaurantsPlanStatusCard), findsNothing);
        expect(find.byType(CloudCommercialStatusCard), findsNothing);
        expect(client.sends, 0);
        expect(directories, 0);
        expect(runtime.access.offlineAvailable, true);
      },
    );
  }
  testWidgets(
    'local cashier cannot mount the Cloud workspace or make a request',
    (tester) async {
      final client = NoHttp();
      final runtime = CloudNativeRuntime(
        product: 'restaurants',
        httpClient: client,
      );
      final scope = ProviderContainer();
      scope.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'fictional-cashier',
        displayName: 'Fictional cashier',
        role: 'cashier',
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
        runtime.dispose();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            home: Scaffold(
              body: PosServicesPage(cloudWorkspace: runtime.access),
            ),
          ),
        ),
      );
      expect(find.text('Owner access required'), findsOneWidget);
      expect(find.byType(CloudWorkspaceCard), findsNothing);
      expect(client.sends, 0);
    },
  );
}
