import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/pos_online_service.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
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
        expect(find.byType(Card), findsNWidgets(3));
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
