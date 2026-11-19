import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/app/pos_app.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/trusted_clock.dart';
import 'package:cave_restaurants/features/sales/pos_screen.dart';
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _NoPreloginHttp extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('Prelogin network forbidden');
  }
}

class _WaitingAuth extends AuthService {
  final ready = Completer<bool>();
  int calls = 0;
  @override
  Future<bool> isFirstRunSetupRequired() {
    calls++;
    return ready.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => TrustedClock.instanceOverride = TrustedClock());
  tearDown(() => TrustedClock.instanceOverride = null);
  for (final language in ['en', 'ar']) {
    testWidgets(
      'actual PosApp prelogin $language mounts no hidden operational workspace or data readers',
      (tester) async {
        final previous = PathProviderPlatform.instance;
        late Directory temp;
        await tester.runAsync(() async {
          temp = await Directory.systemTemp.createTemp(
            'fictional-login-stack-',
          );
          PathProviderPlatform.instance = _Paths(temp.path);
          await AppDatabase.instance.init();
        });
        PackageInfo.setMockInitialValues(
          appName: 'Fictional POS',
          packageName: 'fictional.pos',
          version: '1',
          buildNumber: '1',
          buildSignature: '',
        );
        const window = MethodChannel('window_manager');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(window, (_) async => null);
        final auth = _WaitingAuth();
        final previousHttp = HttpOverrides.current;
        final network = _NoPreloginHttp();
        HttpOverrides.global = network;
        var reads = 0;
        final container = ProviderContainer(
          overrides: [
            authServiceProvider.overrideWithValue(auth),
            currentUserProvider.overrideWith((ref) => null),
            localeProvider.overrideWith((ref) => Locale(language)),
            platformDarkThemeRefreshProvider.overrideWith((ref) async {}),
            productListProvider.overrideWith((ref) async {
              reads++;
              return const [];
            }),
            customerListProvider.overrideWith((ref) async {
              reads++;
              return const [];
            }),
            orderListProvider.overrideWith((ref) async {
              reads++;
              return const [];
            }),
            cartProvider.overrideWith((ref) {
              reads++;
              return CartNotifier();
            }),
            cloudSyncServiceProvider.overrideWithValue(CloudSyncService()),
            licenseStatusProvider.overrideWith((ref) => const Stream.empty()),
          ],
        );
        try {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const PosApp(),
            ),
          );
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(
            tester
                .widget<MaterialApp>(find.byType(MaterialApp))
                .onGenerateInitialRoutes,
            isNotNull,
          );
          expect(auth.calls, 1);
          expect(
            find.byType(DesktopWorkspace, skipOffstage: false),
            findsNothing,
          );
          expect(find.byType(PosScreen, skipOffstage: false), findsNothing);
          expect(reads, 0);
          container.read(localeProvider.notifier).state = Locale(
            language == 'en' ? 'ar' : 'en',
          );
          await tester.pump();
          expect(auth.calls, 1);
          expect(reads, 0);
          expect(network.calls, 0);
          expect(
            await tester.runAsync(
              () => AppDatabase.instance.db.query('orders'),
            ),
            isEmpty,
          );
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          auth.ready.complete(true);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          container.dispose();
          HttpOverrides.global = previousHttp;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(window, null);
          await tester.runAsync(() async {
            await AppDatabase.instance.close();
            PathProviderPlatform.instance = previous;
            await temp.delete(recursive: true);
          });
        }
      },
    );
  }

}
