import 'package:flutter/foundation.dart';
// Synthetic normal-service journey. Reset/reopen is NOT a native app restart,
// installer, OS reboot, process-crash or hardware power-loss qualification.
import 'dart:io';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'package:cave_restaurants/core/services/auth_service.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/inventory_service.dart';
import 'package:cave_restaurants/core/services/order_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:cave_restaurants/core/services/product_service.dart';
import 'package:cave_restaurants/core/services/sale_return_service.dart';
import 'package:cave_restaurants/core/services/pos_product_boundary.dart';
import 'package:cave_restaurants/app/startup_locale.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _NoHttp extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Synthetic journey denies HTTP');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'compiled channel retains one synthetic owner sale and return across bootstrap reinitialization',
    () async {
      final base0 = await Directory.systemTemp.createTemp(
        'isolated-app-journey-',
      );
      final base = Directory(await base0.resolveSymbolicLinks());
      final originalPaths = PathProviderPlatform.instance;
      final originalHttp = HttpOverrides.current;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final noHttp = _NoHttp();
      const vaultChannel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var vaultCalls = 0;
      final vaultRequests = <MethodCall>[];
      messenger.setMockMethodCallHandler(vaultChannel, (call) async {
        vaultCalls++;
        vaultRequests.add(call);
        throw PlatformException(code: 'synthetic_vault_denied');
      });
      final appRoot = p.join(
        base.path,
        'Library',
        'Application Support',
        IsolatedBetaRuntime.appId,
      );
      final canonical =
          IsolatedBetaRuntime.enabled
              ? p.join(
                base.path,
                'Library',
                'Application Support',
                IsolatedBetaRuntime.canonicalAppId,
              )
              : p.join(base.path, 'owned-independent-control');
      await Directory(canonical).create(recursive: true);
      final sentinels = <String, List<int>>{};
      for (final name in [
        IsolatedBetaRuntime.databaseFileName,
        '${IsolatedBetaRuntime.databaseFileName}-wal',
        '${IsolatedBetaRuntime.databaseFileName}-shm',
        '.restore-state.json',
      ]) {
        final file = File(p.join(canonical, name));
        await file.writeAsString('OWNED CANONICAL SENTINEL $name', flush: true);
        sentinels[file.path] = await file.readAsBytes();
      }
      Future<void> bootstrap(String build) async {
        await IsolatedBetaRuntime.prepare(
          identityProbe:
              () async => {
                'appId': IsolatedBetaRuntime.appId,
                'appName': IsolatedBetaRuntime.appName,
                'appVersion': '1.0.0',
                'appBuild': build,
              },
          supportCandidateProbe: () async => appRoot,
          isMacOS: true,
        );
      }

      Future<Map<String, List<Map<String, Object?>>>>
      financialSnapshot() async => {
        for (final table in [
          'users',
          'shop_profile',
          'products',
          'orders',
          'order_items',
          'sale_returns',
          'sale_return_items',
          'stock_movements',
          'due_payments',
        ])
          table: await AppDatabase.instance.db.query(table, orderBy: 'rowid'),
      };
      try {
        HttpOverrides.global = noHttp;
        if (!IsolatedBetaRuntime.enabled) {
          await Directory(appRoot).create(recursive: true);
          PathProviderPlatform.instance = _Paths(appRoot);
        }
        await bootstrap('1');
        // Positive canaries reach the very same active guards as later services.
        expect(() => HttpClient(), throwsStateError);
        if (IsolatedBetaRuntime.enabled) {
          expect(IsolatedBetaRuntime.networkAttemptCount, 1);
          IsolatedBetaRuntime.resetNetworkDiagnosticsForTesting();
        } else {
          expect(noHttp.attempts, 1);
          noHttp.attempts = 0;
        }
        await expectLater(
          const OsCredentialVault().read('synthetic-positive-canary'),
          throwsA(isA<PlatformException>()),
        );
        expect(vaultCalls, 1);
        vaultCalls = 0;
        vaultRequests.clear();
        List<int>? legacyBytes;
        if (IsolatedBetaRuntime.enabled) {
          // Real owned legacy SQLite with Arabic is a positive fallback canary.
          // Beta must stay English/fresh instead of swallowing a garbage-file error.
          sqfliteFfiInit();
          final legacy = await databaseFactoryFfi.openDatabase(
            p.join(appRoot, 'pos_desktop.db'),
            options: OpenDatabaseOptions(singleInstance: false),
          );
          await legacy.execute(
            'CREATE TABLE app_settings(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
          );
          await legacy.insert('app_settings', {'key': 'locale', 'value': 'ar'});
          expect((await legacy.query('app_settings')).single['value'], 'ar');
          await legacy.close();
          legacyBytes =
              await File(p.join(appRoot, 'pos_desktop.db')).readAsBytes();
          expect((await loadStartupLocale()).languageCode, 'en');
        }
        await AppDatabase.instance.init();
        await PreferencesService().ensureTable();
        expect(PosProductBoundary.legacyShopsEnabled, isFalse);
        final auth = AuthService();
        expect(await auth.isFirstRunSetupRequired(), isTrue);
        final owner = await auth.completeFirstRunSetup(
          displayName: 'Synthetic Beta Owner',
          username: 'isolated-owner',
          password: '',
          signInMode: 'open',
          shopName: 'Synthetic isolated shop',
        );
        expect(owner.role, 'owner');
        expect((await auth.loginWithoutAuthentication())?.id, owner.id);
        await InventoryService(CloudSyncService()).configureLocalTracking(
          actorId: owner.id,
          enabled: true,
          reviewed: true,
        );
        final products = ProductService(CloudSyncService());
        final created = await products.create(
          ProductEntity(
            id: 0,
            name: 'Synthetic item',
            sku: 'ISOLATED-ONLY',
            barcode: 'ISOLATED-ONLY',
            costPrice: 2,
            sellPrice: 5,
            stockQty: 10,
            lowStockThreshold: 1,
            currencyCode: 'USD',
          ),
          actorId: owner.id,
        );
        expect(created.limitReached, isFalse);
        final product = (await products.findBySku('ISOLATED-ONLY'))!;
        final sale = await OrderService().createOrder(
          userId: owner.id,
          items: [CartItem(product: product, qty: 2, unitPrice: 5)],
          discountAmount: 0,
          taxAmount: 0,
          paidAmount: 10,
          paymentMethod: 'cash',
          currencyCode: 'USD',
          exchangeRate: 1,
        );
        expect(sale.totalAmount, 10);
        expect((await products.findBySku('ISOLATED-ONLY'))!.stockQty, 8);
        final item = (await OrderService().getItems(sale.id)).single;
        final returns = SaleReturnService();
        final lines = [ReturnLine(item.id, 1, restock: true)];
        final quote = await returns.quote(
          actorId: owner.id,
          orderId: sale.id,
          lines: lines,
        );
        expect(quote.amount, 5);
        await returns.record(
          operationId: 'owned-beta-return',
          actorId: owner.id,
          orderId: sale.id,
          lines: lines,
          reason: 'Synthetic return only',
          method: 'manual',
          expectedAmount: quote.amount,
        );
        expect((await products.findBySku('ISOLATED-ONLY'))!.stockQty, 9);
        expect(await CloudSyncService().getLinkedShopId(), isNull);
        expect(await CloudSyncService().getLinkedEmail(), isNull);
        expect(await CloudSyncService().isSyncEnabled(), isFalse);
        final snapshot = await financialSnapshot();
        final databasePath = await AppDatabase.instance.databasePath;
        expect(p.dirname(databasePath), appRoot);
        void expectOnlyOwnedCredentialRead() {
          // OrderService captures a potential actor for its immutable intent.
          // The existing offline path performs one guarded SecretStore read;
          // it must never consult the canonical service/key when beta is used.
          expect(vaultCalls, 1);
          expect(vaultRequests, hasLength(1));
          expect(vaultRequests.single.method, 'read');
          final args = Map<String, dynamic>.from(
            vaultRequests.single.arguments as Map,
          );
          final options = Map<String, String>.from(args['options'] as Map);
          expect(
            args['key'],
            IsolatedBetaRuntime.enabled
                ? '${IsolatedBetaRuntime.betaAppId}.secret.v1.cloud_sync_id_token'
                : 'restaurants_cloud_sync_id_token',
          );
          expect(
            options['accountName'],
            IsolatedBetaRuntime.enabled
                ? '${IsolatedBetaRuntime.betaAppId}.vault.v1'
                : 'flutter_secure_storage_service',
          );
          expect(options['useDataProtectionKeyChain'], 'false');
        }

        for (final build in ['2', '3']) {
          if (IsolatedBetaRuntime.enabled) {
            expect(IsolatedBetaRuntime.networkAttemptCount, 0);
          }
          expect(noHttp.attempts, 0);
          expectOnlyOwnedCredentialRead();
          await AppDatabase.instance.close();
          IsolatedBetaRuntime.resetForTesting();
          await bootstrap(build);
          if (IsolatedBetaRuntime.enabled) {
            expect(IsolatedBetaRuntime.rootPath, appRoot);
          }
          await AppDatabase.instance.init();
          expect(await AuthService().isFirstRunSetupRequired(), isFalse);
          expect(
            (await AuthService().loginWithoutAuthentication())?.id,
            owner.id,
          );
          expect(await financialSnapshot(), snapshot);
          expect(await AppDatabase.instance.db.query('orders'), hasLength(1));
          expect(
            await AppDatabase.instance.db.query('sale_returns'),
            hasLength(1),
          );
          expect((await products.findBySku('ISOLATED-ONLY'))!.stockQty, 9);
          for (final entry in sentinels.entries) {
            expect(await File(entry.key).readAsBytes(), entry.value);
          }
          if (IsolatedBetaRuntime.enabled) {
            expect(
              await File(p.join(appRoot, 'pos_desktop.db')).readAsBytes(),
              legacyBytes,
            );
            expect(IsolatedBetaRuntime.networkAttemptCount, 0);
          }
        }
        for (final entry in sentinels.entries) {
          expect(await File(entry.key).readAsBytes(), entry.value);
        }
        expectOnlyOwnedCredentialRead();
        expect(noHttp.attempts, 0);
        if (IsolatedBetaRuntime.enabled) {
          expect(IsolatedBetaRuntime.networkAttemptCount, 0);
        }
      } finally {
        await AppDatabase.instance.close();
        IsolatedBetaRuntime.resetForTesting();
        debugDefaultTargetPlatformOverride = null;
        PathProviderPlatform.instance = originalPaths;
        HttpOverrides.global = originalHttp;
        messenger.setMockMethodCallHandler(vaultChannel, null);
        await base.delete(recursive: true);
      }
    },
  );
}
