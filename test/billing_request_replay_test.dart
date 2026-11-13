import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/models/discount_code.dart';
import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

MockClient billingClient(
  Future<http.Response> Function(http.Request) handler,
) => MockClient((request) async {
  if (request.url.path.endsWith('getShopCapacity')) {
    return http.Response(
      '{"result":{"supportedBillingProtocols":["idempotent-billing-v1"]}}',
      200,
    );
  }
  return handler(request);
});

Map<String, dynamic> receipt(
  Map data, {
  String status = 'pending',
  String? method,
}) => {
  'success': true,
  'id': 'receipt',
  'paymentId': 'receipt',
  'requestId': data['requestId'],
  'shopId': data['shopId'],
  'userId': data['expectedActorUid'],
  'planId': data['planId'],
  'amount': data['expectedAmount'],
  'currency': data['expectedCurrency'],
  'originalAmount': data['expectedOriginalAmount'],
  'discountAmount': data['expectedDiscountAmount'],
  'discountCodeId':
      data['discountCodeId'] ??
      (data['discountData'] as Map?)?['discountCodeId'],
  'status': status,
  'method':
      data['expectedAmount'] == 0 ? 'free' : method ?? data['method'] ?? 'cash',
  if (status == 'paid' && data['planId'] != null)
    'subscriptionId': 'subscription',
  if (data['items'] != null)
    'addonItems': [
      for (final item in data['items'])
        {...item, 'renew': item['renew'] == true, 'cycle': data['cycle']},
    ],
  if (data['cycle'] != null) 'cycle': data['cycle'],
  if (method == 'whish') ...{
    'externalId': 'external',
    'collectUrl': 'https://synthetic.test/pay',
  },
};
Future<List<Map<String, Object?>>> journals() => AppDatabase.instance.db.query(
  'app_settings',
  where: "key LIKE 'billing_attempt_%'",
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final service = CloudSyncService();
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cave_billing_replay_');
    PathProviderPlatform.instance = _Paths(dir.path);
    await AppDatabase.instance.init();
    final prefs = PreferencesService();
    await prefs.ensureTable();
    await prefs.setString('cloud_sync_shop_id', 'shop');
    await prefs.setString(
      'cloud_sync_token_expiry',
      DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
    );
    final payload = base64Url
        .encode(utf8.encode('{"user_id":"owner"}'))
        .replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'cloud_sync_id_token': 'header.$payload.signature',
    });
  });
  tearDown(() async {
    await AppDatabase.instance.close();
    await dir.delete(recursive: true);
  });
  Future<AddonOrderResult> addon({int units = 1}) => service.createAddonOrder(
    shopId: 'shop',
    items: [
      {'addonId': 'quantity', 'units': units},
    ],
    cycle: 'monthly',
    method: 'cash',
    quote: BillingQuote.from(amount: 0, currency: 'USD'),
  );
  test(
    'free add-on lost response and restart reuse one ID and grant once',
    () async {
      final ids = <String>[];
      final applied = <String>{};
      var grants = 0;
      var drop = true;
      Future<http.Response> server(http.Request req) async {
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        final id = data['requestId'] as String;
        ids.add(id);
        if (applied.add(id)) grants++;
        if (drop) {
          drop = false;
          throw http.ClientException('synthetic lost response');
        }
        return http.Response(
          jsonEncode({'result': receipt(data, status: 'paid')}),
          200,
        );
      }

      await expectLater(
        http.runWithClient(addon, () => billingClient(server)),
        throwsA(isA<Exception>()),
      );
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      expect(
        (await http.runWithClient(addon, () => billingClient(server))).status,
        'paid',
      );
      expect(ids.toSet(), hasLength(1));
      expect(grants, 1);
      expect(
        await AppDatabase.instance.db.query(
          'app_settings',
          where: "key LIKE 'billing_attempt_%'",
        ),
        isEmpty,
      );
      // A later explicit purchase after confirmed success is a distinct intent.
      await http.runWithClient(addon, () => billingClient(server));
      expect(grants, 2);
    },
  );
  test(
    'unknown Whish keeps its original body and blocks a changed financial intent',
    () async {
      final requests = <Map>[];
      var fail = true;
      var paid = false;
      Future<http.Response> server(http.Request req) async {
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        requests.add(data);
        if (req.url.path.endsWith('verifyWhishPayment')) {
          paid = true;
          return http.Response('{"result":{"status":"paid"}}', 200);
        }
        if (fail) {
          return http.Response(
            '{"error":{"message":"PAYMENT_CREATION_UNCERTAIN"}}',
            503,
          );
        }
        return http.Response(
          jsonEncode({
            'result': receipt(
              data,
              method: 'whish',
              status: paid ? 'paid' : 'pending',
            ),
          }),
          200,
        );
      }

      await expectLater(
        http.runWithClient(
          () => service.createShopPlanPayment(
            shopId: 'shop',
            planId: 'plan',
            description: 'Original',
            quote: BillingQuote.from(amount: 10, currency: 'USD'),
          ),
          () => billingClient(server),
        ),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        http.runWithClient(
          () => service.createShopPlanPayment(
            shopId: 'shop',
            planId: 'another',
            quote: BillingQuote.from(amount: 10, currency: 'USD'),
          ),
          () => billingClient(server),
        ),
        throwsStateError,
      );
      expect(requests, hasLength(1));
      fail = false;
      await http.runWithClient(
        () => service.createShopPlanPayment(
          shopId: 'shop',
          planId: 'plan',
          description: 'Localized change',
          quote: BillingQuote.from(amount: 10, currency: 'USD'),
        ),
        () => billingClient(server),
      );
      expect(requests[1]['requestId'], requests.first['requestId']);
      expect(requests[1]['description'], 'Original');
      expect((await journals()), hasLength(1));
      await http.runWithClient(
        () => service.verifyShopPlanPayment('external'),
        () => billingClient(server),
      );
      expect(
        await AppDatabase.instance.db.query(
          'app_settings',
          where: "key LIKE 'billing_attempt_%'",
        ),
        isEmpty,
      );
    },
  );
  test(
    'cash approval RPC retains one request through lost responses and validates its receipt',
    () async {
      const plan = ShopPlanOption(
        id: 'plan',
        name: 'Plan',
        price: 10,
        currency: 'USD',
        billingCycle: 'monthly',
        tier: 'pro',
      );
      String? id;
      var calls = 0;
      var drop = true;
      var amount = 10;
      Future<http.Response> server(http.Request req) async {
        expect(req.url.pathSegments.last, 'createSubscriptionCashRequest');
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        calls++;
        id ??= data['requestId'] as String;
        expect(data['requestId'], id);
        expect(data['expectedActorUid'], 'owner');
        expect(data['expectedAmount'], 10);
        expect(data['expectedCurrency'], 'USD');
        if (drop) {
          drop = false;
          throw http.ClientException('synthetic lost cash RPC response');
        }
        return http.Response(
          jsonEncode({
            'result': {...receipt(data), 'amount': amount},
          }),
          200,
        );
      }

      Future<void> request() => service.requestCashPayment(
        shopId: 'shop',
        plan: plan,
        description: 'Approval only',
      );
      await expectLater(
        http.runWithClient(request, () => billingClient(server)),
        throwsA(isA<Exception>()),
      );
      await http.runWithClient(request, () => billingClient(server));
      expect(calls, 2);
      amount = 11;
      await expectLater(
        http.runWithClient(request, () => billingClient(server)),
        throwsStateError,
      );
      expect(
        (await AppDatabase.instance.db.query(
          'app_settings',
          where: "key LIKE 'billing_attempt_%'",
        )).single['value'],
        contains(id!),
      );
    },
  );
  test(
    'only an explicit no-effect cash quote rejection retires its exact attempt',
    () async {
      const plan = ShopPlanOption(
        id: 'plan',
        name: 'Plan',
        price: 10,
        currency: 'USD',
        billingCycle: 'monthly',
        tier: 'pro',
      );
      Future<void> request() => service.requestCashPayment(
        shopId: 'shop',
        plan: plan,
        description: 'Approval only',
      );
      await expectLater(
        http.runWithClient(
          request,
          () => billingClient(
            (_) async => http.Response(
              '{"error":{"message":"CASH_QUOTE_RECONCILIATION_REQUIRED","details":{"noEffects":true,"requestNotCreated":true}}}',
              400,
            ),
          ),
        ),
        throwsA(isA<CloudCallableException>()),
      );
      expect(
        await AppDatabase.instance.db.query(
          'app_settings',
          where: "key LIKE 'billing_attempt_%'",
        ),
        isEmpty,
      );
      await expectLater(
        http.runWithClient(
          request,
          () => billingClient(
            (_) async =>
                http.Response('{"error":{"message":"ACCOUNT_CHANGED"}}', 400),
          ),
        ),
        throwsA(isA<CloudCallableException>()),
      );
      expect(
        await AppDatabase.instance.db.query(
          'app_settings',
          where: "key LIKE 'billing_attempt_%'",
        ),
        hasLength(1),
      );
    },
  );
  test('unbound paid add-on acknowledgement retains intent', () async {
    await expectLater(
      http.runWithClient(
        addon,
        () => billingClient(
          (_) async => http.Response(
            '{"result":{"status":"paid","paymentId":"receipt"}}',
            200,
          ),
        ),
      ),
      throwsStateError,
    );
    expect(await journals(), hasLength(1));
  });
  test(
    'wrong canonical receipt identity money basket and success retain exact ID',
    () async {
      for (final change in <Map<String, dynamic>>[
        {'requestId': 'foreign_request'},
        {'shopId': 'other'},
        {'userId': 'other'},
        {'currency': 'JOD'},
        {'amount': 1},
        {'originalAmount': 1},
        {'discountAmount': 1},
        {'discountCodeId': 'other'},
        {'success': false},
        {'addonItems': []},
        {
          'addonItems': [
            {
              'addonId': 'quantity',
              'units': 2,
              'renew': false,
              'cycle': 'monthly',
            },
          ],
        },
        {'method': 'whish'},
        {'id': 'other'},
        {'status': 'approved'},
      ]) {
        await expectLater(
          http.runWithClient(
            addon,
            () => billingClient((req) async {
              final data = (jsonDecode(req.body) as Map)['data'] as Map;
              return http.Response(
                jsonEncode({
                  'result': {...receipt(data, status: 'paid'), ...change},
                }),
                200,
              );
            }),
          ),
          throwsStateError,
        );
        expect(await journals(), hasLength(1));
      }
    },
  );
  test(
    'old backend capability never reaches creation or stores an intent',
    () async {
      var calls = 0;
      await expectLater(
        http.runWithClient(
          addon,
          () => MockClient((req) async {
            calls++;
            expect(req.url.path, endsWith('getShopCapacity'));
            return http.Response('{"result":{}}', 200);
          }),
        ),
        throwsStateError,
      );
      expect(calls, 1);
      expect(await journals(), isEmpty);
    },
  );
  test('actor or shop switch during capability cannot retarget creation', () async {
    for (final shopSwitch in [false, true]) {
      await PreferencesService().setString('cloud_sync_shop_id', 'shop');
      String token(String uid) =>
          'header.${base64Url.encode(utf8.encode(jsonEncode({'user_id': uid}))).replaceAll('=', '')}.signature';
      FlutterSecureStorage.setMockInitialValues({
        'cloud_sync_id_token': token('owner'),
      });
      await expectLater(
        http.runWithClient(
          addon,
          () => MockClient((req) async {
            expect(req.url.path, endsWith('getShopCapacity'));
            if (shopSwitch) {
              await PreferencesService().setString(
                'cloud_sync_shop_id',
                'other',
              );
            } else {
              FlutterSecureStorage.setMockInitialValues({
                'cloud_sync_id_token': token('other'),
              });
            }
            return http.Response(
              '{"result":{"supportedBillingProtocols":["idempotent-billing-v1"]}}',
              200,
            );
          }),
        ),
        throwsStateError,
      );
      expect(await journals(), isEmpty);
    }
  });
  test('actor switch after server reply preserves unresolved intent', () async {
    await expectLater(
      http.runWithClient(
        addon,
        () => billingClient((req) async {
          final data = (jsonDecode(req.body) as Map)['data'] as Map;
          await PreferencesService().setString(
            'cloud_central_product_uid',
            'other',
          );
          return http.Response(
            jsonEncode({'result': receipt(data, status: 'paid')}),
            200,
          );
        }),
      ),
      throwsStateError,
    );
    expect(await journals(), hasLength(1));
  });
  test(
    'JOD .001 cash request stays nonzero and validates full receipt',
    () async {
      const plan = ShopPlanOption(
        id: 'plan',
        name: 'Plan',
        price: .001,
        currency: 'JOD',
        billingCycle: 'monthly',
        tier: 'pro',
      );
      await http.runWithClient(
        () => service.requestCashPayment(
          shopId: 'shop',
          plan: plan,
          description: 'test',
        ),
        () => billingClient((req) async {
          final data = (jsonDecode(req.body) as Map)['data'] as Map;
          expect(data['expectedAmount'], .001);
          expect(data['expectedOriginalAmount'], .001);
          return http.Response(jsonEncode({'result': receipt(data)}), 200);
        }),
      );
      expect(await journals(), hasLength(1));
    },
  );
  test(
    'uncertain request cannot be released by a later no-effect quote rejection',
    () async {
      await expectLater(
        http.runWithClient(
          addon,
          () => billingClient((_) async => throw http.ClientException('lost')),
        ),
        throwsA(anything),
      );
      final original = (await journals()).single['value'];
      await expectLater(
        http.runWithClient(
          addon,
          () => billingClient(
            (_) async => http.Response(
              '{"error":{"message":"PAYMENT_QUOTE_RECONCILIATION_REQUIRED","details":{"noEffects":true,"requestNotCreated":true}}}',
              400,
            ),
          ),
        ),
        throwsA(anything),
      );
      expect((await journals()).single['value'], original);
    },
  );
  test('free plan requires success and subscription binding', () async {
    Future<void> run(Map<String, dynamic> changes) => http.runWithClient(
      () => service.activateFreePlan(
        shopId: 'shop',
        planId: 'free',
        quote: BillingQuote.from(amount: 0, currency: 'USD'),
      ),
      () => billingClient((req) async {
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        return http.Response(
          jsonEncode({
            'result': {...receipt(data, status: 'paid'), ...changes},
          }),
          200,
        );
      }),
    );
    await expectLater(run({'subscriptionId': null}), throwsStateError);
    expect(await journals(), hasLength(1));
    await expectLater(run({'success': false}), throwsStateError);
    expect(await journals(), hasLength(1));
    await run({});
    expect(await journals(), isEmpty);
  });
  test(
    'Whish unsafe URL never returned and pending survives restart',
    () async {
      Future<dynamic> run(String url) => http.runWithClient(
        () => service.createShopPlanPayment(
          shopId: 'shop',
          planId: 'plan',
          quote: BillingQuote.from(amount: 10, currency: 'USD'),
        ),
        () => billingClient((req) async {
          final data = (jsonDecode(req.body) as Map)['data'] as Map;
          return http.Response(
            jsonEncode({
              'result': {...receipt(data, method: 'whish'), 'collectUrl': url},
            }),
            200,
          );
        }),
      );
      await expectLater(run('http://synthetic.test'), throwsStateError);
      final id =
          jsonDecode((await journals()).single['value'] as String)['requestId'];
      await AppDatabase.instance.close();
      await AppDatabase.instance.init();
      await run('https://synthetic.test/pay');
      expect(
        jsonDecode((await journals()).single['value'] as String)['requestId'],
        id,
      );
    },
  );
  test(
    'discount quote uses currency-rounded percentage before subtraction',
    () {
      final q = BillingQuote.from(
        amount: 1.005,
        currency: 'JOD',
        discount: const DiscountCode(id: 'd', code: 'D', value: 10),
      );
      expect(q.discountAmount, .101);
      expect(q.total, .904);
      final usd = BillingQuote.from(
        amount: 1.005,
        currency: 'USD',
        discount: const DiscountCode(id: 'd', code: 'D', value: 10),
      );
      expect(usd.originalAmount, 1.01);
      expect(usd.discountAmount, .1);
      expect(usd.total, .91);
      expect(BillingQuote.from(amount: .001, currency: 'JOD').total, .001);
    },
  );
  test(
    'failed journal clear keeps original request and retry cannot duplicate grant',
    () async {
      final ids = <String>[];
      Future<http.Response> server(http.Request req) async {
        final data = (jsonDecode(req.body) as Map)['data'] as Map;
        ids.add(data['requestId'] as String);
        return http.Response(
          jsonEncode({'result': receipt(data, status: 'paid')}),
          200,
        );
      }

      await AppDatabase.instance.db.execute(
        "CREATE TEMP TRIGGER reject_billing_delete BEFORE DELETE ON app_settings WHEN OLD.key LIKE 'billing_attempt_%' BEGIN SELECT RAISE(ABORT, 'synthetic clear failure'); END",
      );
      await expectLater(
        http.runWithClient(addon, () => billingClient(server)),
        throwsA(anything),
      );
      expect(await journals(), hasLength(1));
      await AppDatabase.instance.db.execute(
        'DROP TRIGGER reject_billing_delete',
      );
      await http.runWithClient(addon, () => billingClient(server));
      expect(ids.toSet(), hasLength(1));
      expect(await journals(), isEmpty);
    },
  );

  test(
    'review-required add-on receipt remains unresolved and never claims requested success',
    () async {
      await expectLater(
        http.runWithClient(
          () => service.createAddonOrder(
            shopId: 'shop',
            items: [
              {'addonId': 'quantity', 'units': 1},
            ],
            cycle: 'monthly',
            method: 'cash',
            quote: BillingQuote.from(amount: 1, currency: 'USD'),
          ),
          () => billingClient((req) async {
            final data = (jsonDecode(req.body) as Map)['data'] as Map;
            return http.Response(
              jsonEncode({'result': receipt(data, status: 'review_required')}),
              200,
            );
          }),
        ),
        throwsStateError,
      );
      expect(
        jsonDecode((await journals()).single['value'] as String)['status'],
        'review_required',
      );
    },
  );
}
