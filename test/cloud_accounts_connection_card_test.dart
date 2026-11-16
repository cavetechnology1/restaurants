import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/services/cloud_product_access.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/features/settings/widgets/cloud_accounts_connection_card.dart';

class Broker implements CloudAccountsBroker {
  int calls = 0, revokes = 0;
  bool revokeFails = false;
  Completer<CloudAccountsGrant>? wait;
  CloudAccountsGrant get grant => CloudAccountsGrant(
    token: 'synthetic',
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.example.test',
    clientId: 'test-native',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );
  @override
  Future<CloudAccountsGrant> connect() async {
    calls++;
    return wait?.future ?? grant;
  }

  @override
  Future<void> revoke(CloudAccountsGrant grant) async {
    revokes++;
    if (revokeFails) throw StateError('synthetic');
  }
}

void main() {
  late Broker broker;
  late CloudProductAccess access;
  late http.Client client;
  int requests = 0;
  setUp(() {
    broker = Broker();
    requests = 0;
    final wire =
        jsonDecode(
              File('tool/cloud_native_status_fixture.json').readAsStringSync(),
            )
            as Map;
    final b = wire['binding'];
    client = MockClient((r) async {
      requests++;
      final route = wire['plans'];
      return http.Response(
        jsonEncode(route['body']),
        200,
        headers: Map<String, String>.from(route['headers']),
      );
    });
    access = CloudProductAccess(
      broker: broker,
      origin: Uri.parse('https://cloud.example.test'),
      accountsClientId: 'test-native',
      binding: CloudProductBinding(
        subscription: b['subscription'],
        organization: b['organization'],
        product: b['product'],
        instance: b['instance'],
      ),
      httpClient: client,
    );
  });
  tearDown(() {
    access.dispose();
    client.close();
  });
  Future<void> mount(WidgetTester t, {bool configured = true}) => t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CloudAccountsConnectionCard(
            access: configured ? access : null,
          ),
        ),
      ),
    ),
  );
  testWidgets('unconfigured is offline with no dead login', (t) async {
    await mount(t, configured: false);
    expect(find.byKey(const Key('cloud-account-action')), findsNothing);
    expect(requests, 0);
    expect(broker.calls, 0);
    expect(
      find.text('Free offline • No Cave account required'),
      findsOneWidget,
    );
  });
  testWidgets('connect then load then disconnect clears plans', (t) async {
    await mount(t);
    await t.tap(find.byKey(const Key('cloud-account-action')));
    await t.pumpAndSettle();
    expect(broker.calls, 1);
    expect(requests, 0);
    await t.tap(find.byKey(const Key('cloud-load-plans')));
    await t.pumpAndSettle();
    expect(requests, 1);
    await t.tap(find.byKey(const Key('cloud-account-action')));
    await t.pumpAndSettle();
    expect(access.connected, false);
    expect(broker.revokes, 1);
    expect(find.byKey(const Key('cloud-request-standard')), findsNothing);
    expect(access.offlineAvailable, true);
  });
  testWidgets('double connect guarded and disposal discards late grant', (
    t,
  ) async {
    broker.wait = Completer();
    await mount(t);
    final b = t.widget<OutlinedButton>(
      find.byKey(const Key('cloud-account-action')),
    );
    b.onPressed!();
    b.onPressed!();
    await t.pump();
    expect(broker.calls, 1);
    await t.pumpWidget(const SizedBox());
    broker.wait!.complete(broker.grant);
    await t.pumpAndSettle();
    expect(access.connected, false);
    expect(broker.revokes, 1);
  });
  testWidgets(
    'remote revocation error says unconfirmed, local offline preserved',
    (t) async {
      await mount(t);
      await t.tap(find.byKey(const Key('cloud-account-action')));
      await t.pumpAndSettle();
      broker.revokeFails = true;
      await t.tap(find.byKey(const Key('cloud-account-action')));
      await t.pumpAndSettle();
      expect(access.connected, false);
      expect(
        find.text(
          'Disconnected on this device. Remote session revocation could not be confirmed.',
        ),
        findsOneWidget,
      );
      expect(access.offlineAvailable, true);
    },
  );
  testWidgets('cancel sign-in preserves offline and discards late result', (
    t,
  ) async {
    broker.wait = Completer();
    await mount(t);
    await t.tap(find.byKey(const Key('cloud-account-action')));
    await t.pump();
    await t.tap(find.byKey(const Key('cloud-cancel-connect')));
    await t.pump();
    broker.wait!.complete(broker.grant);
    await t.pumpAndSettle();
    expect(access.connected, false);
    expect(access.offlineAvailable, true);
    expect(requests, 0);
  });
}
