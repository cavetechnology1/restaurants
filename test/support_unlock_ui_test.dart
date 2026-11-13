// The login screen's recovery dialog: the Install ID is reachable and
// shown even while locked out - the one piece of the support-unlock flow
// that's specific to this screen. The actual crypto/state-machine
// correctness of resetOwnerPasswordWithSupportToken (invalid/expired/
// wrong-device/already-used/success) is covered exhaustively in
// recovery_key_service_test.dart against a throwaway test key.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/auth/login_screen.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.basePath);
  final String basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    // LoginScreen's sidebar-free build still reads the app version via
    // package_info_plus, which has no test-environment implementation.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/package_info'),
          (call) async => call.method == 'getAll'
              ? {
                  'appName': 'Cave Restaurants',
                  'packageName': 'technology.cave.restaurants',
                  'version': '1.0.0',
                  'buildNumber': '1',
                }
              : null,
        );
    tempDir = await Directory.systemTemp.createTemp('cave_restaurants_support_unlock_ui_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    await AppDatabase.instance.init();
    await PreferencesService().ensureTable();
    // First-run setup already completed, so the normal login form (not the
    // owner-setup card) is what renders.
    await AuthService().completeFirstRunSetup(
      displayName: 'Rita',
      username: 'rita',
      password: 'correct-horse-1',
    );
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<void> pumpLoginScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: [AppLocalizations.delegate],
          supportedLocales: supportedLocales,
          home: LoginScreen(),
        ),
      ),
    );
    await _settle(tester);
  }

  testWidgets('the Install ID is reachable from the recovery dialog while locked out', (
    tester,
  ) async {
    await pumpLoginScreen(tester);

    await tester.tap(find.text('Forgot credentials? Use recovery key'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Lost your recovery key too? Contact Cave support'));
    await _settle(tester);

    expect(find.text('Your Device ID'), findsOneWidget);
    final selectable = tester.widget<SelectableText>(find.byType(SelectableText).last);
    expect(selectable.data, isNotEmpty);
    expect(selectable.data!.length, greaterThanOrEqualTo(16));
  });
}
