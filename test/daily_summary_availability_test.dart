import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/features/reports/daily_summary_screen.dart';
import 'package:cave_restaurants/features/shared/nav_menu.dart';

class SummaryCloud extends CloudSyncService {
  int reads = 0;
  @override
  Future<bool> isSyncEnabled() async {
    reads++;
    return false;
  }
}

void main() {
  test(
    'navigation only includes the shared summary for the legacy capability',
    () {
      expect(
        posNavMenu
            .expand((group) => group.items)
            .any((item) => item.route == Routes.dailySummary),
        PosProductBoundary.legacyShopsEnabled,
      );
      expect(
        navGroupOf(Routes.dailySummary),
        PosProductBoundary.legacyShopsEnabled ? 'overview' : null,
      );
      expect(navGroupOf(Routes.dashboard), 'overview');
      expect(navGroupOf(Routes.analytics), 'money');
    },
  );
  for (final locale in ['en', 'ar']) {
    for (final role in ['owner', 'manager', 'cashier']) {
      testWidgets(
        'direct $locale summary route respects $role and reads no retired data by default',
        (tester) async {
          var legacyReads = 0, moneyReads = 0;
          final cloud = SummaryCloud(), routes = <String>[];
          final container = ProviderContainer(
            overrides: [
              cloudSyncServiceProvider.overrideWith((_) {
                legacyReads++;
                return cloud;
              }),
              moneyFormatterProvider.overrideWith((_) {
                moneyReads++;
                return (value, {code}) => '$value';
              }),
            ],
          );
          container.read(currentUserProvider.notifier).state = UserSession(
            id: 1,
            username: 'fictional',
            displayName: 'Fictional local user',
            role: role,
          );
          tester.view.physicalSize = const Size(480, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            container.dispose();
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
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
                  body: WorkspaceScope(
                    navigate: (settings) => routes.add(settings.name!),
                    child: buildRoutePage(
                      const RouteSettings(name: Routes.dailySummary),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final t = AppLocalizations.of(
            tester.element(find.byType(DailySummaryScreen)),
          );
          if (PosProductBoundary.legacyShopsEnabled) {
            expect(legacyReads, 1);
            expect(cloud.reads, 1);
            expect(find.text(t.tr('summaryNotLinked')), findsOneWidget);
            expect(
              find.byKey(const Key('summary-local-dashboard')),
              findsNothing,
            );
            return;
          }
          expect(legacyReads, 0);
          expect(cloud.reads, 0);
          expect(moneyReads, 0);
          expect(find.text(t.tr('summaryLocalTitle')), findsOneWidget);
          expect(find.text(t.tr('summaryNotLinked')), findsNothing);
          if (role == 'owner' || role == 'manager') {
            await tester.tap(find.byKey(const Key('summary-local-dashboard')));
            await tester.tap(find.byKey(const Key('summary-local-analytics')));
            expect(routes, [Routes.dashboard, Routes.analytics]);
            container
                .read(currentUserProvider.notifier)
                .state = const UserSession(
              id: 2,
              username: 'other',
              displayName: 'Cashier',
              role: 'cashier',
            );
            // A previously rendered button still rechecks current local authority.
            final callback =
                tester
                    .widget<OutlinedButton>(
                      find.byKey(const Key('summary-local-analytics')),
                    )
                    .onPressed!;
            callback();
            expect(routes, [Routes.dashboard, Routes.analytics]);
            await tester.pump();
            expect(
              find.byKey(const Key('summary-local-analytics')),
              findsNothing,
            );
          } else {
            expect(
              find.byKey(const Key('summary-local-dashboard')),
              findsNothing,
            );
            expect(
              find.byKey(const Key('summary-local-analytics')),
              findsNothing,
            );
            expect(find.text(t.tr('summaryLocalRestricted')), findsOneWidget);
          }
        },
      );
    }
  }
}
