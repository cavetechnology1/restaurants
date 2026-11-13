import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/app/desktop_workspace.dart';
import 'package:cave_restaurants/app/router.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/features/shared/app_shell.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_workspace_');
    PathProviderPlatform.instance = _Paths(temp.path);
    await AppDatabase.instance.init();
    PackageInfo.setMockInitialValues(
      appName: 'Cave Restaurants',
      packageName: 'technology.cave.restaurants',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await temp.delete(recursive: true);
  });

  testWidgets(
    'drawer position and page input survive navigation; forms still return',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 800));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProvider.overrideWith(
              (_) => const UserSession(
                id: 1,
                username: 'owner',
                displayName: 'Owner',
                role: 'owner',
              ),
            ),
            isOnlineProvider.overrideWith((_) => Stream.value(false)),
            // This test concerns navigation, not background notification I/O.
            shopNotificationsProvider.overrideWith(
              (_) => Stream.value(const []),
            ),
            localStorageHealthProvider.overrideWith((_) => Stream.value(null)),
            licenseStatusProvider.overrideWith((_) => const Stream.empty()),
            silentUpdateCheckProvider.overrideWith((_) async => null),
          ],
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate],
            supportedLocales: supportedLocales,
            home: DesktopWorkspace(
              initialSettings: const RouteSettings(name: Routes.products),
              pageBuilder:
                  (settings) => Scaffold(
                    body: TextField(key: ValueKey('input:${settings.name}')),
                  ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final sidebar = tester.state(find.byType(AppSidebar));
      final scroll =
          tester
              .widget<SingleChildScrollView>(
                find.byKey(const PageStorageKey('app-sidebar-scroll')),
              )
              .controller!;
      scroll.jumpTo(180);
      await tester.enterText(
        find.byKey(const ValueKey('input:/products')),
        'keep my search',
      );
      final navigator = tester.state<NavigatorState>(
        find.byType(WorkspaceNavigator),
      );
      await navigator.pushReplacementNamed(Routes.customers);
      await tester.pump();
      expect(tester.state(find.byType(AppSidebar)), same(sidebar));
      expect(scroll.offset, 180);
      await navigator.pushReplacementNamed(Routes.products);
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('input:/products')))
            .controller,
        isNull,
      );
      expect(find.text('keep my search'), findsOneWidget);
      final form = navigator.pushNamed<bool>(Routes.productForm);
      await tester.pumpAndSettle();
      navigator.pop(true);
      await tester.pumpAndSettle();
      expect(await form, true);
      expect(find.text('keep my search'), findsOneWidget);
      final previousSessionForm = navigator.pushNamed<dynamic>(
        Routes.productForm,
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopWorkspace)),
      );
      container.read(currentUserProvider.notifier).state = const UserSession(
        id: 2,
        username: 'cashier',
        displayName: 'Cashier',
        role: 'cashier',
      );
      await tester.pump();
      await tester.pumpAndSettle();
      expect(await previousSessionForm, isNull);
      expect(find.byKey(const ValueKey('input:/products/form')), findsNothing);
      expect(find.text('keep my search'), findsNothing);
      await navigator.pushReplacementNamed(Routes.analytics);
      await tester.pump();
      expect(find.byKey(const ValueKey('input:/analytics')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.binding.setSurfaceSize(null);
    },
  );
}
