import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Vault implements CredentialVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Headers extends Fake implements HttpHeaders {
  @override
  ContentType? contentType;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, Map<String, dynamic> body)
    : super(Stream.value(utf8.encode(jsonEncode(body))));
  @override
  final int statusCode;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final HttpClientResponse response;
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  void write(Object? object) {}
  @override
  Future<HttpClientResponse> close() async => response;
}

class _AdmissionHttp extends Fake implements HttpClient {
  _AdmissionHttp(this.denial);
  final String denial;
  final requests = <String>[];
  @override
  Future<HttpClientRequest> postUrl(Uri uri) async {
    requests.add('POST ${uri.path}');
    if (uri.host != '127.0.0.1' || uri.path != '/session') {
      throw StateError('Unexpected authentication request: $uri');
    }
    return _Request(
      _Response(denial == 'denied' ? 403 : 200, {
        'productUid': 'synthetic-owner',
        'projectId': 'demo-restaurants-unconfigured',
        'expiresAt':
            DateTime.now()
                .subtract(const Duration(minutes: 1))
                .millisecondsSinceEpoch,
      }),
    );
  }

  @override
  void close({bool force = false}) {}
}

// Browser interaction and HTTP are synthetic. Lease parsing, vault
// restore/discard, account binding and cloud guards use production code.
class _ReconnectClient extends CaveAccountsClient {
  _ReconnectClient(
    Uri origin,
    _Vault vault,
    this.replacement,
    HttpClient httpClient,
  ) : super(
        accountsOrigin: origin,
        productExchange: origin.resolve('/native-exchange'),
        clientId: 'cave-restaurants-desktop',
        productProjectId: 'demo-restaurants-unconfigured',
        firebaseApiKey: 'synthetic',
        vault: vault,
        localOnly: true,
        httpClient: httpClient,
      );
  final CloudSession replacement;
  int browserAttempts = 0;
  @override
  Future<CloudSession> signInDesktop({String language = 'en'}) async {
    browserAttempts++;
    await vault.write(
      'cave.accounts.session.demo-restaurants-unconfigured',
      jsonEncode(replacement.toJson()),
    );
    return replacement;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final denial in ['expired', 'denied']) {
    test(
      '$denial admission/reconnect preserves local business data and blocks uploads',
      () async {
        final previousPaths = PathProviderPlatform.instance;
        final directory = await Directory.systemTemp.createTemp(
          'pos_revocation_',
        );
        PathProviderPlatform.instance = _Paths(directory.path);
        FlutterSecureStorage.setMockInitialValues({});
        final admissionHttp = _AdmissionHttp(denial);
        final requests = admissionHttp.requests;
        CloudSession session(String token) => CloudSession(
          productUid: 'synthetic-owner',
          projectId: 'demo-restaurants-unconfigured',
          email: 'owner@example.test',
          idToken: token,
          refreshToken: 'synthetic-refresh',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        );
        final vault = _Vault();
        await vault.write(
          'cave.accounts.session.demo-restaurants-unconfigured',
          jsonEncode(session('existing-token').toJson()),
        );
        final client = _ReconnectClient(
          Uri.parse('http://127.0.0.1:1'),
          vault,
          session('replacement-token'),
          admissionHttp,
        );
        try {
          await AppDatabase.instance.init();
          final db = AppDatabase.instance.db;
          final prefs = PreferencesService();
          await prefs.ensureTable();
          for (final entry
              in {
                'cloud_central_product_uid': 'synthetic-owner',
                'cloud_central_shop_id': 'synthetic-shop',
                'cloud_sync_shop_id': 'synthetic-shop',
                'cloud_sync_email': 'owner@example.test',
                'cloud_sync_enabled': 'true',
              }.entries) {
            await prefs.setString(entry.key, entry.value);
          }
          final productId = await db.insert('products', {
            'name': 'Offline product',
            'sku': 'LOCAL',
            'barcode': '',
            'sell_price': 10.0,
            'cost_price': 3.0,
            'stock_qty': 7.0,
            'currency_code': 'USD',
            'sync_status': 'pending',
          });
          await db.insert('orders', {
            'receipt_number': 'LOCAL-KEEP',
            'user_id': 1,
            'subtotal': 10.0,
            'total_amount': 10.0,
            'paid_amount': 0.0,
            'due_amount': 10.0,
            'status': 'due',
            'source': 'pos',
            'sync_status': 'pending',
          });
          final before = <String, List<Map<String, Object?>>>{};
          for (final table in ['orders', 'products', 'users', 'app_settings']) {
            before[table] = await db.query(table);
          }
          final order = OrderEntity.fromMap(before['orders']!.single);
          final cloud = CloudSyncService(
            accountsClient: client,
            centralAccounts: true,
          );
          int unexpectedProductRequests = 0;
          await http.runWithClient(
            () async {
              expect((await client.restore())?.idToken, 'existing-token');
              expect(
                (await cloud.pushProductToCloud(productId)).success,
                false,
              );
              expect((await cloud.pushOrderToCloud(order, [])).success, false);
              expect(
                client.browserAttempts,
                0,
                reason: 'Background sync must never open sign-in',
              );
              expect(
                requests.length,
                2,
                reason:
                    'Both real upload entry points must reach admission guard',
              );
              final reconnect = await cloud.signInWithAccounts();
              expect(reconnect.success, false);
              expect(client.browserAttempts, 1);
              expect(
                await client.restore(),
                isNull,
                reason: 'Rejected replacement must not remain usable',
              );
              expect(
                (await cloud.pushProductToCloud(productId)).success,
                false,
              );
              expect((await cloud.pushOrderToCloud(order, [])).success, false);
            },
            () => MockClient((request) async {
              unexpectedProductRequests++;
              return http.Response('{}', 500);
            }),
          );
          expect(
            unexpectedProductRequests,
            0,
            reason: 'No product API request, including writes, is permitted',
          );
          expect(requests, ['POST /session', 'POST /session', 'POST /session']);
          for (final table in before.keys) {
            expect(
              await db.query(table),
              before[table],
              reason: '$table must survive denial/reconnect unchanged',
            );
          }
        } finally {
          client.dispose();
          await AppDatabase.instance.close();
          PathProviderPlatform.instance = previousPaths;
          await directory.delete(recursive: true);
        }
      },
    );
  }
}
