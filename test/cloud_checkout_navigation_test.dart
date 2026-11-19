import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_native_runtime.dart';
import 'cloud_commercial_core_test.dart' as fixtures;

// Only the owned loopback callback uses a socket. Accounts and Cloud use this
// synthetic HTTP fixture; checkout navigation is recorded, never launched.
void main() {
  const product = 'restaurants';
  for (final origin in [
    'https://whish.money',
    'https://fictional-collect.whish.money',
  ]) {
    test(
      'current $product checkout opens $origin only after explicit choice',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'fictional-checkout-navigation-',
        );
        final target = CloudBackendTarget(
          project: 'fictional-cloud',
          database: '(default)',
          namespace: 'cloud_tenant_sets/fictional_checkout_navigation',
          publicOrigin: 'https://cloud.cave.technology',
          accountsOrigin: 'https://accounts.cave.technology',
          accountsAudience: 'https://managed-accounts.example.test',
        );
        final opened = <Uri>[], actions = <String>[];
        Map<String, dynamic>? launch;
        var instance = '', contextState = 'bound', creation = 'not_started';
        final url = Uri.parse('$origin/checkout/fictional_order');
        http.Response json(Object body, {bool cloud = false}) => http.Response(
          jsonEncode(body),
          200,
          headers: {
            'content-type': 'application/json',
            'cache-control': 'no-store',
            if (cloud) 'x-cave-cloud-target': target.binding,
          },
        );
        Map<String, Object?> subscription() {
          final row = fixtures.subscription();
          row['product'] = product;
          row['instance'] = instance;
          row['entitlement'] = {
            ...Map<String, Object?>.from(row['entitlement'] as Map),
            'product': product,
            'instance': instance,
            'evaluatedAt': DateTime.now().millisecondsSinceEpoch,
          };
          return row;
        }

        Map<String, Object?> payment() {
          final now = DateTime.now().millisecondsSinceEpoch;
          return {
            ...fixtures.payment('fictional_order', creation: creation),
            'product': product,
            'instance': instance,
            'createdAt': now,
            'checkoutExpiresAt': now + 1800000,
            'coverageStart': now,
            'coverageEnd': now + 2592000000,
          };
        }

        // Order terms are immutable across detail reads, as in Cloud's contract.
        Map<String, Object?>? retainedPayment;
        final client = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (request.url.origin == target.accountsOrigin) {
            expect(request.headers.containsKey('authorization'), false);
            expect(body['clientId'], 'cave-$product-native');
            if (request.url.path.endsWith('session-launch-v1')) {
              launch = body;
              return json({
                'launchId': 'L' * 43,
                'authorizeUrl':
                    '${target.accountsOrigin}/authorize/native-cloud?launch=${'L' * 43}',
              });
            }
            if (request.url.path.endsWith('session-redeem-v1')) {
              expect(body['code'], 'C' * 43);
              expect(body['redirectUri'], launch!['redirectUri']);
              final now = DateTime.now().millisecondsSinceEpoch;
              return json({
                'token': 'T' * 43,
                'issuer': target.accountsOrigin,
                'audience': target.publicOrigin,
                'clientId': 'cave-$product-native',
                'product': product,
                'issuedAt': now,
                'expiresAt': now + 3600000,
              });
            }
            expect(request.url.path, '/api/native/cloud/session-revoke-v1');
            return json({'revoked': true});
          }
          expect(request.url.origin, target.publicOrigin);
          expect(request.url.path, '/native/$product/v1/commands');
          expect(request.headers['authorization'], 'Bearer ${'T' * 43}');
          expect(request.headers['x-cave-cloud-target'], target.binding);
          final action = body['action'] as String;
          actions.add(action);
          switch (action) {
            case 'workspace.organizations':
              return json({
                'availability': 'indexed',
                'coverage': 'known_memberships_only',
                'organizations': [
                  {
                    'organization': 'org',
                    'name': 'Fictional organization',
                    'role': 'owner',
                  },
                ],
                'revision': 1,
                'next': null,
              }, cloud: true);
            case 'installation.context':
              instance = body['instance'] as String;
              return json({
                'actor': 'fictional_owner',
                'role': 'owner',
                'organization': 'org',
                'product': product,
                'instance': instance,
                'state': contextState,
                'revision': 1,
              }, cloud: true);
            case 'payment.detail':
              retainedPayment ??= payment();
              return json({
                ...retainedPayment!,
                'provider': {
                  ...Map<String, Object?>.from(
                    retainedPayment!['provider'] as Map,
                  ),
                  'creation': creation,
                },
                'canReconcile': creation != 'not_started',
              }, cloud: true);
            case 'subscription.detail':
              return json(subscription(), cloud: true);
            case 'subscription.history':
              return json(fixtures.history(), cloud: true);
            case 'subscription.list':
              return json(
                fixtures.page('subscriptions', [subscription()]),
                cloud: true,
              );
            case 'payment.list':
              return json(
                fixtures.page('orders', [
                  {
                    ...retainedPayment!,
                    'provider': {
                      ...Map<String, Object?>.from(
                        retainedPayment!['provider'] as Map,
                      ),
                      'creation': creation,
                    },
                    'canReconcile': creation != 'not_started',
                  },
                ]),
                cloud: true,
              );
            case 'payment.checkout':
              creation = 'ready';
              return json({
                'order': 'fictional_order',
                'checkoutUrl': url.toString(),
                'creation': 'ready',
                'status': 'unknown',
                'paymentVerified': false,
                'settlementQualified': false,
                'entitlementActivated': false,
              }, cloud: true);
            default:
              fail('Unexpected automatic action: $action');
          }
        });
        final runtime = CloudNativeRuntime(
          product: product,
          profile: CloudNativeProfile.qualifiedRelease(
            target: target,
            qualificationSha256: 'a' * 64,
            targetBinding: target.binding,
          ),
          httpClient: client,
          supportDirectory: () async => directory,
          openBrowser: (uri) async {
            opened.add(uri);
            if (uri.host == 'accounts.cave.technology') {
              final callback = Uri.parse(
                launch!['redirectUri'] as String,
              ).replace(
                queryParameters: {
                  'code': 'C' * 43,
                  'state': launch!['state'] as String,
                },
              );
              expect(callback.host, '127.0.0.1');
              final loopback = HttpClient();
              try {
                final response =
                    await (await loopback.getUrl(callback)).close();
                expect(response.statusCode, 200);
                await response.drain<void>();
              } finally {
                loopback.close(force: true);
              }
            }
            return true;
          },
        );
        try {
          expect(await runtime.openCheckout(url), false);
          expect(await runtime.access.connect(), true);
          await runtime.access.discover();
          expect(await runtime.access.bind('org', acknowledged: true), true);
          final journey = runtime.access.commercial!;
          expect(journey.connected, true);
          await journey.loadPayment('fictional_order');
          expect(journey.failed, false);
          await journey.createCheckout(acknowledged: true);
          expect(journey.failed, false);
          expect(journey.lastCheckout!.checkoutUrl, url);
          expect(
            opened,
            hasLength(1),
            reason: 'Obtaining checkout never opens a browser automatically',
          );
          for (final wrong in [
            '$origin/checkout/foreign_order',
            'https://whish.money.evil.invalid/checkout/fictional_order',
            'https://whish.money:8443/checkout/fictional_order',
            'http://whish.money/checkout/fictional_order',
          ]) {
            expect(await runtime.openCheckout(Uri.parse(wrong)), false);
          }
          expect(await runtime.openCheckout(url), true);
          expect(opened, [opened.first, url]);
          await journey.loadPayment('fictional_order');
          expect(journey.lastCheckout, isNull);
          expect(
            await runtime.openCheckout(url),
            false,
            reason: 'A cleared older checkout is not authority',
          );
          await journey.createCheckout(acknowledged: true);
          expect(journey.lastCheckout!.checkoutUrl, url);
          contextState = 'revoked';
          expect(await runtime.access.bind('org', acknowledged: true), false);
          expect(await runtime.openCheckout(url), false);
          await runtime.access.disconnect();
          expect(await runtime.openCheckout(url), false);
          runtime.dispose();
          expect(await runtime.openCheckout(url), false);
          expect(opened, hasLength(2));
          expect(
            actions.where((value) => value == 'payment.checkout'),
            hasLength(2),
          );
        } finally {
          runtime.dispose();
          await directory.delete(recursive: true);
        }
      },
    );
  }
}
