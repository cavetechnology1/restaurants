import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/auth/first_run_setup_card.dart';
import 'package:cave_restaurants/features/auth/login_screen.dart';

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
    throw StateError('First-run routing must not create an online client');
  }
}

Future<void> _until(WidgetTester tester, bool Function() complete) async {
  final deadline = Stopwatch()..start();
  while (!complete() && deadline.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(complete(), true);
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform previousPaths;
  late _NoNetwork network;
  HttpOverrides? previousNetwork;
  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    PackageInfo.setMockInitialValues(
      appName: 'Fictional business',
      packageName: 'fictional.business',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    previousPaths = PathProviderPlatform.instance;
    directory = await Directory.systemTemp.createTemp(
      'fictional-first-run-route-',
    );
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    network = _NoNetwork();
    previousNetwork = HttpOverrides.current;
    HttpOverrides.global = network;
  });
  tearDown(() async {
    HttpOverrides.global = previousNetwork;
    debugDefaultTargetPlatformOverride = null;
    await AppDatabase.instance.close();
    PathProviderPlatform.instance = previousPaths;
    await directory.delete(recursive: true);
  });
  for (final language in ['en', 'ar']) {
    testWidgets(
      'first-run $language routes only to an available optional service after local owner setup',
      (tester) async {
        try {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: Locale(language),
                supportedLocales: supportedLocales,
                localizationsDelegates: const [
                  AppLocalizations.delegate,
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                initialRoute: Routes.login,
                routes: {
                  Routes.login: (_) => const LoginScreen(),
                  Routes.dashboard:
                      (_) => const Scaffold(
                        body: Text('Fictional local workspace'),
                      ),
                  Routes.settings:
                      (context) => Scaffold(
                        body: Text(
                          'Fictional settings: ${ModalRoute.of(context)!.settings.arguments}',
                        ),
                      ),
                },
              ),
            ),
          );
          await _until(
            tester,
            () => find.byType(FirstRunSetupCard).evaluate().isNotEmpty,
          );
          // Real local setup validates owner/data behavior separately from the
          // recovery-key UI. Exercise the mounted LoginScreen completion callback.
          final setup = tester.widget<FirstRunSetupCard>(
            find.byType(FirstRunSetupCard),
          );
          final session = await tester.runAsync(
            () => AuthService().completeFirstRunSetup(
              displayName: 'Fictional Owner',
              username: 'fictional-owner',
              password: '',
              shopName: 'Fictional business',
              signInMode: 'open',
            ),
          );
          setup.onDone(session!);
          final native = CloudNativeSetupPolicy.enabled;
          if (native || PosProductBoundary.legacyShopsEnabled) {
            await _until(
              tester,
              () => find.byType(SimpleDialog).evaluate().isNotEmpty,
            );
            final t = AppLocalizations(Locale(language));
            expect(
              find.text(
                t.tr(native ? 'firstRunServicesDesc' : 'firstRunCloudDesc'),
              ),
              findsOneWidget,
            );
            await tester.tap(
              find.text(t.tr(native ? 'firstRunServices' : 'firstRunCloud')),
            );
            final destination = native ? 'posServices' : 'account';
            await _until(
              tester,
              () =>
                  find
                      .text('Fictional settings: $destination')
                      .evaluate()
                      .isNotEmpty,
            );
          } else {
            await _until(
              tester,
              () =>
                  find.text('Fictional local workspace').evaluate().isNotEmpty,
            );
            expect(find.byType(SimpleDialog), findsNothing);
          }
          expect(container.read(currentUserProvider)?.id, session.id);
          expect(
            await tester.runAsync(
              () => AuthService().isFirstRunSetupRequired(),
            ),
            false,
          );
          expect(network.attempts, 0);
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}
