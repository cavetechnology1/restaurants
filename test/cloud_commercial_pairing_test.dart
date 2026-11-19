// Opt-in actual Cloud source + local SDK/emulator pairing. The gateway retains
// its HTTPS Cloud origin; only this injected test bridge forwards to an owned
// loopback server. Accounts and Whish are synthetic, never live evidence.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cave_restaurants/core/services/cloud_commercial_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_intent_store.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_journey.dart';
import 'package:cave_restaurants/core/services/cloud_commercial_status.dart';
import 'package:cave_restaurants/core/services/cloud_plan_http_gateway.dart';
import 'package:cave_restaurants/core/services/cloud_plan_journey.dart';
import 'package:cave_restaurants/core/services/cloud_status_http_transport.dart';
import 'package:cave_restaurants/core/services/cloud_native_profile.dart';
import 'package:cave_restaurants/core/services/cloud_workspace_access.dart';
import 'package:cave_restaurants/core/services/cloud_accounts_session_provider.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';

// Inherit the real factory inside an explicitly scoped loopback-only test zone.
class _LoopbackHttp extends HttpOverrides {}

class _Sessions implements CloudSessionProvider {
  _Sessions(this.token);
  final String token;
  @override
  String? currentSessionKey = 'pairing-owner-session';
  @override
  Future<CloudSessionLease> lease() async => CloudSessionLease(
    token: token,
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: 'cave-restaurants-native',
    sessionKey: currentSessionKey!,
    expiresAt: DateTime.utc(2027),
  );
}

class _GrantBroker implements CloudAccountsBroker {
  _GrantBroker(this.token);
  final String token;
  @override
  Future<CloudAccountsGrant> connect() async => CloudAccountsGrant(
    token: token,
    issuer: 'https://accounts.cave.technology',
    audience: 'https://cloud.cave.technology',
    clientId: 'cave-restaurants-native',
    expiresAt: DateTime.utc(2027),
  );
  @override
  Future<void> revoke(CloudAccountsGrant grant) async {}
}

class _Server {
  _Server(this.process) {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          try {
            final value = Map<String, Object?>.from(jsonDecode(line) as Map);
            if (value['type'] == 'ready') {
              ready.complete(value);
              return;
            }
            final pending = requests.remove(value['id']);
            if (value.containsKey('error')) {
              pending?.completeError(StateError(value['error'] as String));
            } else {
              pending?.complete(
                Map<String, Object?>.from(value['result'] as Map),
              );
            }
          } catch (error) {
            if (!ready.isCompleted) ready.completeError(error);
          }
        });
    process.stderr.transform(utf8.decoder).listen((value) {
      if (diagnostics.length < 12000) diagnostics.write(value);
    });
    process.exitCode.then((code) {
      if (!ready.isCompleted) {
        ready.completeError(
          StateError('Pairing server exited $code: $diagnostics'),
        );
      }
      for (final p in requests.values) {
        if (!p.isCompleted) {
          p.completeError(StateError('Pairing server exited $code'));
        }
      }
      requests.clear();
    });
  }
  final Process process;
  final ready = Completer<Map<String, Object?>>();
  final requests = <int, Completer<Map<String, Object?>>>{};
  final diagnostics = StringBuffer();
  int next = 0;
  bool closed = false;
  Future<Map<String, Object?>> control(
    String op, [
    Map<String, Object?> fields = const {},
  ]) async {
    final id = ++next, result = Completer<Map<String, Object?>>();
    requests[id] = result;
    process.stdin.writeln(jsonEncode({'id': id, 'op': op, ...fields}));
    await process.stdin.flush();
    return result.future.timeout(const Duration(seconds: 15));
  }

  Future<Map<String, Object?>> close() async {
    if (closed) return {};
    closed = true;
    try {
      final verified = await control('shutdown');
      await process.stdin.close();
      expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);
      return verified;
    } finally {
      process.kill();
    }
  }
}

void main() {
  final cloud = Platform.environment['CAVE_CLOUD_SOURCE'];
  final configured =
      cloud != null &&
      cloud.startsWith('/') &&
      Platform.environment['CLOUD_TEST_FIRESTORE_HOST'] == '127.0.0.1:8799' &&
      Platform.environment['CLOUD_TEST_ADMIN_SDK']?.startsWith('/') == true;
  test(
    'actual Cloud native commercial source pairs with Dart gateways, durable recovery and installation isolation',
    () async {
      final process = await Process.start('node', [
        '--experimental-strip-types',
        'tool/cloud_commercial_pairing_server.mjs',
        cloud!,
        'restaurants',
      ], workingDirectory: Directory.current.path);
      final server = _Server(process);
      addTearDown(() async {
        await server.close();
      });
      final ready = await server.ready.future.timeout(
        const Duration(seconds: 20),
      );
      expect(ready['sourceWorktreeClean'], true);
      expect(ready['sourceCommit'], matches(RegExp(r'^[a-f0-9]{40}$')));
      expect(ready['sourceDigest'], matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(ready['qualifiedNativeExport'], true);
      final target = CloudBackendTarget.parse(ready['target']);
      final qualified = CloudNativeProfile.qualifiedRelease(
        target: target,
        targetBinding: ready['targetBinding'] as String,
        qualificationSha256: ready['sourceDigest'] as String,
      );
      final port = ready['port'] as int, tokens = ready['tokens'] as Map;
      var now = DateTime.fromMillisecondsSinceEpoch(
        ready['now'] as int,
        isUtc: true,
      );
      final root = await Directory.systemTemp.createTemp(
        'restaurants_cloud_pairing_',
      );
      addTearDown(() => root.delete(recursive: true));
      final network = IOClient(
        HttpOverrides.runWithHttpOverrides(() => HttpClient(), _LoopbackHttp()),
      );
      addTearDown(network.close);
      final bridge = MockClient((request) async {
        expect(request.url.origin, 'https://cloud.cave.technology');
        expect(
          RegExp(r'^/native/(pos|restaurants)/v1/').hasMatch(request.url.path),
          true,
        );
        expect(request.headers['x-cave-cloud-target'], qualified.targetBinding);
        expect(request.headers.containsKey('cookie'), false);
        expect(request.headers.containsKey('origin'), false);
        final local =
            http.Request(
                request.method,
                Uri.http('127.0.0.1:$port', request.url.path),
              )
              ..followRedirects = false
              ..maxRedirects = 0
              ..headers.addAll(request.headers)
              ..bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await network.send(local));
      });
      addTearDown(bridge.close);
      // Send valid organization-creation bodies to the actual raw export with
      // missing/foreign target headers. No SDK load or domain write may follow.
      for (final header in [null, '0' * 64]) {
        final denied = await network.post(
          Uri.http('127.0.0.1:$port', '/native/restaurants/v1/commands'),
          headers: {
            'authorization': 'Bearer ${tokens['owner']}',
            'content-type': 'application/json',
            if (header != null) 'x-cave-cloud-target': header,
          },
          body: jsonEncode({
            'action': 'organization.create',
            'product': 'restaurants',
            'organization': 'rejected_target_org',
            'name': 'Fictional rejected target',
            'key': 'rejected-target-key',
            'acknowledged': true,
          }),
        );
        expect(denied.statusCode, 403);
        expect(denied.headers['x-cave-cloud-target'], qualified.targetBinding);
        expect(jsonDecode(denied.body)['error'], 'commercial_target_mismatch');
      }
      final rejected = await server.control('stats');
      expect(rejected['sdkLoads'], 0);
      expect(rejected['rejectedTargetOrganizationExists'], false);
      expect(rejected['creates'], 0);
      final access = CloudWorkspaceAccess(
        product: 'restaurants',
        profile: qualified,
        broker: _GrantBroker(tokens['owner'] as String),
        httpClient: bridge,
        prepareIntent:
            (_) async => throw StateError('Explicit enrollment below'),
        prepareEnrollmentAttempt: (_, __, ___, load) => load(),
        now: () => now,
      );
      addTearDown(access.dispose);
      expect(
        await access.connect(),
        true,
        reason:
            'Qualified composition accepts the native public-origin grant, not the managed receiver audience',
      );
      final sessions = access.sessions;
      final gateway = HttpCloudCommercialGateway(
        origin: Uri.parse('https://cloud.cave.technology'),
        expectedTargetBinding: qualified.targetBinding,
        accountsAudience: target.publicOrigin,
        accountsClientId: 'cave-restaurants-native',
        sessions: sessions,
        httpClient: bridge,
        now: () => now,
      );
      final plans = access.gateway;
      Future<CloudCommercialScope> enroll(
        String instance,
        String subscription,
      ) async {
        final before = await plans.installationContext(
          product: 'restaurants',
          organization: 'org',
          instance: instance,
          isCurrent: () => true,
        );
        expect(before['state'], 'unbound');
        await plans.bindInstallation(
          product: 'restaurants',
          organization: 'org',
          instance: instance,
          key: 'bind_$instance',
          acknowledged: true,
          isCurrent: () => true,
        );
        final context = await plans.installationContext(
          product: 'restaurants',
          organization: 'org',
          instance: instance,
          isCurrent: () => true,
        );
        expect(context['state'], 'bound');
        final scope = CloudCommercialScope(
          targetBinding: qualified.targetBinding,
          actor: context['actor'] as String,
          role: context['role'] as String,
          organization: 'org',
          product: 'restaurants',
          instance: instance,
        );
        final journey = CloudPlanJourney(
          binding: CloudProductBinding(
            targetBinding: qualified.targetBinding,
            organization: 'org',
            product: 'restaurants',
            instance: instance,
            subscription: subscription,
          ),
          gateway: plans,
        );
        await journey.load();
        expect(journey.failed, false);
        await journey.requestPending('standard');
        expect(journey.failed, false);
        expect(journey.pending, true);
        journey.dispose();
        return scope;
      }

      final scope = await enroll('primary_install', 'primary_subscription');
      CloudCommercialJourney make(CloudCommercialScope selected, String file) =>
          CloudCommercialJourney(
            scope: selected,
            gateway: gateway,
            intents: FileCloudCommercialIntentStore(
              targetBinding: qualified.targetBinding,
              File('${root.path}/$file.json'),
              now: () => now,
            ),
            now: () => now,
          );
      var journey = make(scope, 'primary');
      await journey.refresh();
      expect(journey.failed, false);
      expect(journey.subscriptions.map((s) => s.subscription), [
        'primary_subscription',
      ]);
      expect(
        journey.payments,
        isEmpty,
        reason: 'Other installations, tenants and products stay private',
      );
      await journey.loadSubscription('primary_subscription');
      expect(journey.selectedSubscription?.state, 'pending');
      await server.control('lose', {'action': 'payment.prepare'});
      await journey.preparePayment(acknowledged: true);
      expect(journey.failed, true);
      expect(journey.uncertain, true);
      expect(journey.recovery, hasLength(1));
      final original = journey.recovery.single,
          order = original.command['order'] as String;
      final saved = await File('${root.path}/primary.json').readAsString();
      for (final forbidden in [
        'synthetic-pairing-secret',
        tokens['owner'],
        'checkoutUrl',
        'https://',
      ]) {
        expect(saved.contains(forbidden as String), false);
      }
      journey.dispose();
      journey = make(scope, 'primary');
      await journey.refresh();
      final statsBefore = await server.control('stats');
      await journey.retryIntent(journey.recovery.single, acknowledged: true);
      expect(journey.failed, false);
      expect(journey.recovery, isEmpty);
      expect(journey.selectedPayment?.order, order);
      expect(journey.selectedPayment?.price.amount, 1234);
      expect(journey.selectedPayment?.price.currency, 'USD');
      final statsAfter = await server.control('stats');
      expect(
        statsAfter['orders'],
        statsBefore['orders'],
        reason: 'Lost preparation replays the exact retained order',
      );
      await journey.createCheckout(acknowledged: true);
      expect(journey.failed, false);
      expect(journey.lastCheckout?.checkoutUrl?.host, 'pay.whish.money');
      expect(journey.selectedPayment?.paymentVerified, false);
      expect(journey.selectedSubscription?.state, 'pending');
      await server.control('provider', {'order': order, 'status': 'success'});
      await journey.reconcilePayment();
      expect(journey.failed, false);
      expect(journey.selectedPayment?.paymentState, 'settled');
      expect(journey.selectedPayment?.paymentVerified, true);
      expect(journey.selectedSubscription?.state, 'active');
      final statusTransport = HttpCloudStatusTransport(
        origin: Uri.parse('https://cloud.cave.technology'),
        expectedTargetBinding: qualified.targetBinding,
        accountsAudience: target.publicOrigin,
        accountsClientId: 'cave-restaurants-native',
        sessions: sessions,
        httpClient: bridge,
        now: () => now,
      );
      final binding = CloudProductBinding(
        targetBinding: qualified.targetBinding,
        subscription: 'primary_subscription',
        organization: 'org',
        product: 'restaurants',
        instance: 'primary_install',
      );
      final status = await statusTransport.read(binding);
      expect(status['schemaVersion'], 2);
      expect(status['subscription'], binding.subscription);
      expect(CloudCommercialStatus.parse(status, binding, now).features, [
        'online_reports',
      ]);
      final first = journey.selectedPayment!;
      await journey.prepareRenewal(acknowledged: true);
      expect(journey.failed, false);
      final renewal = journey.selectedPayment!;
      expect(renewal.previousOrder, order);
      expect(renewal.order, isNot(order));
      expect(renewal.coverageStart.isBefore(first.coverageEnd), false);
      expect(
        journey.selectedSubscription?.state,
        'active',
        reason: 'A future renewal does not remove current paid coverage',
      );
      await journey.createCheckout(acknowledged: true);
      expect(journey.failed, false);
      await server.control('provider', {
        'order': renewal.order,
        'status': 'success',
      });
      await journey.reconcilePayment();
      expect(journey.failed, false);
      now = renewal.coverageStart.add(const Duration(milliseconds: 1));
      await server.control('advance', {'now': now.millisecondsSinceEpoch});
      await journey.loadPayment(renewal.order);
      expect(journey.failed, false);
      expect(journey.selectedSubscription?.state, 'active');
      await journey.mutateSubscription(
        'cancel_at_period_end',
        acknowledged: true,
      );
      expect(journey.failed, false);
      expect(journey.selectedSubscription?.cancelAt, renewal.coverageEnd);
      await journey.mutateSubscription('keep_active', acknowledged: true);
      expect(journey.failed, false);
      expect(journey.selectedSubscription?.cancelAt, isNull);
      await journey.mutateSubscription('cancel_now', acknowledged: true);
      expect(journey.failed, false);
      expect(journey.selectedSubscription?.state, 'canceled');
      expect(journey.history, hasLength(3));
      expect(journey.history.map((e) => e['operation']), [
        'cancel_now',
        'keep_active',
        'cancel_at_period_end',
      ]);
      for (final wrong in [
        'other_order',
        'foreign_order',
        'other_product_order',
      ]) {
        await expectLater(
          gateway.command(scope, {
            'action': 'payment.detail',
            'order': wrong,
          }, isCurrent: () => true),
          throwsA(isA<CloudStatusUnavailable>()),
        );
      }
      await expectLater(
        gateway.command(scope, {
          'action': 'subscription.detail',
          'subscription': 'other_subscription',
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      // The same principal/token cannot authorize the other product's native route.
      final beforeProductDenial = await server.control('stats');
      await expectLater(
        gateway.command(
          CloudCommercialScope(
            actor: scope.actor,
            role: scope.role,
            organization: scope.organization,
            product: 'pos',
            instance: scope.instance,
            targetBinding: qualified.targetBinding,
          ),
          {'action': 'payment.list', 'offset': 0, 'revision': null},
          isCurrent: () => true,
        ),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      final afterProductDenial = await server.control('stats');
      expect(afterProductDenial['orders'], beforeProductDenial['orders']);
      expect(afterProductDenial['creates'], beforeProductDenial['creates']);
      final viewerSessions = _Sessions(tokens['viewer'] as String);
      final viewerPlans = HttpCloudPlanGateway(
        origin: Uri.parse('https://cloud.cave.technology'),
        expectedTargetBinding: qualified.targetBinding,
        accountsAudience: target.publicOrigin,
        accountsClientId: 'cave-restaurants-native',
        sessions: viewerSessions,
        httpClient: bridge,
        now: () => now,
      );
      final viewerContext = await viewerPlans.installationContext(
        product: 'restaurants',
        organization: 'org',
        instance: 'primary_install',
        isCurrent: () => true,
      );
      expect(viewerContext['actor'], 'viewer');
      expect(viewerContext['role'], 'viewer');
      expect(viewerContext['state'], 'bound');
      final viewerScope = CloudCommercialScope(
        targetBinding: qualified.targetBinding,
        actor: 'viewer',
        role: 'viewer',
        organization: 'org',
        product: 'restaurants',
        instance: 'primary_install',
      );
      final viewerGateway = HttpCloudCommercialGateway(
        origin: Uri.parse('https://cloud.cave.technology'),
        expectedTargetBinding: qualified.targetBinding,
        accountsAudience: target.publicOrigin,
        accountsClientId: 'cave-restaurants-native',
        sessions: viewerSessions,
        httpClient: bridge,
        now: () => now,
      );
      final viewerPayment = await viewerGateway.command(viewerScope, {
        'action': 'payment.detail',
        'order': renewal.order,
      }, isCurrent: () => true);
      expect(viewerPayment['canCheckout'], false);
      expect(viewerPayment['canReconcile'], false);
      final beforeViewerWrite = (await server.control('stats'))['lookups'];
      await expectLater(
        viewerGateway.command(viewerScope, {
          'action': 'payment.reconcile',
          'order': renewal.order,
        }, isCurrent: () => true),
        throwsA(isA<CloudStatusUnavailable>()),
      );
      expect((await server.control('stats'))['lookups'], beforeViewerWrite);
      final unknownScope = await enroll(
        'unknown_install',
        'unknown_subscription',
      );
      var uncertain = make(unknownScope, 'unknown');
      await uncertain.loadSubscription('unknown_subscription');
      await uncertain.preparePayment(acknowledged: true);
      expect(uncertain.failed, false);
      final unknownOrder = uncertain.selectedPayment!.order;
      await server.control('unknownNext');
      await server.control('lose', {'action': 'payment.checkout'});
      await uncertain.createCheckout(acknowledged: true);
      expect(uncertain.failed, true);
      expect(uncertain.recovery, hasLength(1));
      final dispatched = (await server.control('stats'))['creates'];
      uncertain.dispose();
      uncertain = make(unknownScope, 'unknown');
      await uncertain.refresh();
      await uncertain.retryIntent(
        uncertain.recovery.single,
        acknowledged: true,
      );
      expect(uncertain.failed, false);
      expect(uncertain.recovery, isEmpty);
      expect(uncertain.selectedPayment?.order, unknownOrder);
      expect(uncertain.selectedPayment?.creation, 'unknown');
      expect(uncertain.selectedPayment?.paymentVerified, false);
      expect(uncertain.selectedSubscription?.state, 'pending');
      expect(
        (await server.control('stats'))['creates'],
        dispatched,
        reason: 'Unknown provider dispatch is never created again',
      );
      final stats = await server.control('stats');
      expect(stats['receipts'] as int, greaterThanOrEqualTo(2));
      expect((stats['actions'] as List).length, greaterThan(31));
      await server.control('revoke');
      await uncertain.refresh();
      expect(uncertain.failed, true);
      expect(uncertain.offlineAvailable, true);
      sessions.invalidate();
      expect(uncertain.connected, false);
      expect(uncertain.payments, isEmpty);
      journey.dispose();
      uncertain.dispose();
      final verified = await server.close();
      expect(verified['sourceWorktreeClean'], true);
      expect(verified['sourceCommit'], ready['sourceCommit']);
      expect(verified['sourceDigest'], ready['sourceDigest']);
      // Non-secret exact-source evidence for the qualification log.
      debugPrint(
        'Cloud pairing source ${verified['sourceCommit']} digest ${verified['sourceDigest']}; qualified raw native export, target request/response guard, public native grant; SDK13.10.0, loopback emulator8799, synthetic Accounts/Whish only.',
      );
    },
    skip:
        configured
            ? false
            : 'Explicit CAVE_CLOUD_SOURCE, SDK13.10.0 directory and loopback emulator8799 required',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
