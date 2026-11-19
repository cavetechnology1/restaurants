import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'package:cave_restaurants/core/services/license_service.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/features/auth/user_management_screen.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late AuthService auth;
  late ProviderContainer scope;
  late UserEntity owner;
  int legacyReads = 0;
  Future<void> prepare({LicenseService? license}) async {
    directory = await Directory.systemTemp.createTemp('fictional-local-staff-');
    PathProviderPlatform.instance = _Paths(directory.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('local_sign_in_mode', 'open');
    auth = AuthService(license: license);
    var main = await auth.mainOwner();
    if (main == null) {
      await auth.createUser(
        username: 'fictional_owner',
        displayName: 'Fictional owner',
        role: 'owner',
        password: 'fixture-owner-password',
      );
      main = await auth.mainOwner();
    }
    owner = main!;
    await auth.updateUser(owner.id, displayName: 'Fictional owner');
    owner = (await auth.mainOwner())!;
    await auth.createUser(
      username: 'fictional_employee',
      displayName: 'Fictional employee',
      role: 'cashier',
      password: 'fixture-employee',
    );
    legacyReads = 0;
    scope = ProviderContainer(
      overrides: [
        authServiceProvider.overrideWithValue(auth),
        cloudSyncLinkedEmailProvider.overrideWith((ref) async {
          legacyReads++;
          return 'obsolete-shops@example.test';
        }),
        cloudCapacityProvider.overrideWith((ref) async {
          legacyReads++;
          throw StateError('Legacy capacity must not be read');
        }),
        if (license != null)
          localCapacityProvider.overrideWith((ref) => license.localLimits()),
      ],
    );
    scope.read(currentUserProvider.notifier).state = UserSession(
      id: owner.id,
      username: owner.username,
      displayName: owner.displayName,
      role: 'owner',
    );
  }

  Future<void> mount(
    WidgetTester tester,
    String language, {
    void Function(RouteSettings)? navigation,
  }) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('ar')],
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            onGenerateRoute: (settings) {
              navigation?.call(settings);
              return MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('destination')),
              );
            },
            home: const Scaffold(body: UserManagementScreen()),
          ),
        ),
      );
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (find.text('Fictional employee').evaluate().isNotEmpty &&
            !scope.read(localCapacityProvider).isLoading) {
          break;
        }
      }
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    scope.dispose();
    await tester.runAsync(() async {
      await AppDatabase.instance.close();
      await directory.delete(recursive: true);
    });
  }

  for (final language in ['en', 'ar']) {
    testWidgets(
      'local staff $language show actual free capacity and only the configured account surface',
      (tester) async {
        await tester.runAsync(() => prepare());
        RouteSettings? destination;
        await mount(tester, language, navigation: (r) => destination = r);
        final t = AppLocalizations.of(
          tester.element(find.byType(UserManagementScreen)),
        );
        if (CloudNativeSetupPolicy.requested &&
            const String.fromEnvironment('CAVE_NATIVE_CLOUD_MODE') ==
                'development') {
          expect(CloudNativeSetupPolicy.enabled, isTrue);
        }
        expect(
          find.textContaining(
            t
                .tr('employeeAllowance')
                .replaceAll('{used}', '1')
                .replaceAll('{limit}', '1'),
          ),
          findsOneWidget,
        );
        if (PosProductBoundary.legacyShopsEnabled) {
          expect(legacyReads, 1);
          expect(
            find.textContaining('obsolete-shops@example.test'),
            findsOneWidget,
          );
          expect(
            find.textContaining(t.tr('employeeFreeAllowanceBody')),
            findsOneWidget,
          );
        } else {
          expect(legacyReads, 0);
          expect(
            find.textContaining(t.tr('localEmployeeAllowanceBody')),
            findsOneWidget,
          );
          for (final key in [
            'employeeFreeAllowanceBody',
            'mainOwnerNoCloud',
            'usersCaveAccountBody',
            'roleHelp_owner',
          ]) {
            expect(find.textContaining(t.tr(key)), findsNothing);
          }
          expect(
            find.textContaining('obsolete-shops@example.test'),
            findsNothing,
          );
          final link = find.byKey(const Key('employees-online-services'));
          if (CloudNativeSetupPolicy.enabled) {
            expect(link, findsOneWidget);
            final before = await tester.runAsync(() => auth.listUsers());
            await tester.ensureVisible(link);
            await tester.tap(link);
            await tester.pumpAndSettle();
            expect(destination?.name, '/settings');
            expect(destination?.arguments, 'posServices');
            expect(
              (await tester.runAsync(
                () => auth.listUsers(),
              ))!.map((u) => u.toMap()).toList(),
              before!.map((u) => u.toMap()).toList(),
            );
          } else {
            expect(link, findsNothing);
            expect(find.text(t.tr('goToAccount')), findsNothing);
          }
        }
        await finish(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
    );
  }
  testWidgets('local manager gets no online account shortcut', (tester) async {
    await tester.runAsync(() => prepare());
    scope.read(currentUserProvider.notifier).state = const UserSession(
      id: 99,
      username: 'manager',
      displayName: 'Local manager',
      role: 'manager',
    );
    await mount(tester, 'en');
    expect(find.byKey(const Key('employees-online-services')), findsNothing);
    expect(find.text('Go to Account'), findsNothing);
    if (!PosProductBoundary.legacyShopsEnabled) expect(legacyReads, 0);
    await finish(tester);
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));
  testWidgets(
    'synthetic scoped local allowance is displayed without promising a Cloud upgrade',
    (tester) async {
      // Ephemeral test-only Restaurants authority. The copied POS registration
      // fixture must remain rejected by the real Restaurants verifier.
      final pair = CryptoUtils.generateRSAKeyPair();
      final body = base64Url.encode(
        utf8.encode(
          jsonEncode({
            'schemaVersion': 1,
            'issuer': 'restaurants-unconfigured',
            'audience': 'cave-restaurants',
            'purpose': 'registration',
            'installationId': 'fictional-restaurants-installation',
            'accountId': 'fictional-owner',
            'edition': 'registeredFree',
          }),
        ),
      );
      final signature = CryptoUtils.rsaSign(
        pair.privateKey as RSAPrivateKey,
        Uint8List.fromList(utf8.encode(body)),
        algorithmName: 'SHA-256/RSA',
      );
      final token = '$body.${base64Url.encode(signature)}';
      final license = LicenseService(
        verificationKey: CryptoUtils.encodeRSAPublicKeyToPem(
          pair.publicKey as RSAPublicKey,
        ),
      );
      await tester.runAsync(() => prepare(license: license));
      await tester.runAsync(() async {
        final prefs = PreferencesService();
        await prefs.setString(
          'pos_installation_id',
          'fictional-restaurants-installation',
        );
        expect(await license.cacheRegistration(token), true);
        scope.invalidate(localCapacityProvider);
        await auth.createUser(
          username: 'second',
          displayName: 'Second employee',
          role: 'cashier',
          password: 'fixture-employee',
        );
      });
      await mount(tester, 'en');
      expect(
        find.textContaining('Active local employees: 2 / 3.'),
        findsOneWidget,
      );
      if (!PosProductBoundary.legacyShopsEnabled) {
        expect(legacyReads, 0);
        expect(
          find.textContaining('Registered Free includes three'),
          findsNothing,
        );
        expect(find.textContaining('paid shop plan'), findsNothing);
      }
      await finish(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
  testWidgets(
    'adding beyond the real free allowance leaves staff unchanged and gives local guidance',
    (tester) async {
      await tester.runAsync(() => prepare());
      await mount(tester, 'en');
      final before = (await tester.runAsync(() => auth.listUsers()))!;
      await tester.ensureVisible(find.text('Add Local Employee'));
      await tester.tap(find.text('Add Local Employee'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField).first,
        'Blocked second employee',
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('Create'));
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
          if (find
              .textContaining('Your local employee allowance is used.')
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
      });
      await tester.pump();
      final message =
          PosProductBoundary.legacyShopsEnabled
              ? 'Your local employee allowance is used. Deactivate an unused employee or choose a paid shop plan with a larger employee allowance.'
              : 'Your local employee allowance is used. Deactivate an unused employee before adding or reactivating another.';
      expect(find.text(message), findsOneWidget);
      expect(
        (await tester.runAsync(
          () => auth.listUsers(),
        ))!.map((u) => u.toMap()).toList(),
        before.map((u) => u.toMap()).toList(),
      );
      await finish(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
}
