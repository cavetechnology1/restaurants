import 'dart:async';

import 'web_order_projection_client.dart';
import 'web_order_projection_store.dart';

/// Shared serialization boundary for projection and explicit account/shop/till
/// changes. It does not replace server authorization. Production callers must
/// route EVERY context transition through [transition], including sign-out.
class WebOrderProjectionSession {
  Future<void> _tail = Future<void>.value();

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    // A failed operation must not poison later sign-out or recovery.
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<T> transition<T>(Future<T> Function() changeContext) =>
      _exclusive(changeContext);

  Future<void> release(
    WebOrderProjectionClient client,
    WebOrderProjectionRequest request,
    WebOrderReleaseTransport transport,
  ) => _exclusive(() => client.release(request, transport));

  Future<WebOrderReceiptProjection?> loadSaved(
    WebOrderProjectionClient client,
    WebOrderProjectionRequest request,
  ) => _exclusive(() => client.loadSaved(request));

  Future<WebOrderReceiptProjection> record(
    WebOrderProjectionClient client,
    WebOrderProjectionRequest request,
  ) => _exclusive(() => client.record(request));
}

/// Bound to a verified authenticated session by the eventual native integration.
/// Must use the issuing service's authenticated callable protocol, never an
/// arbitrary URL or an actor supplied in the payload. No live implementation is
/// installed by this feature. Tokens are deliberately absent from this API.
abstract interface class ProjectionAuthenticatedOperations {
  Future<String?> currentActorUid();
  Future<void> claim(Map<String, Object?> input);
  Future<Map<String, Object?>> record(Map<String, Object?> input);
}

/// Disabled by default. Only dispatches the agreed non-economic operations.
/// The source request has already been persisted by WebOrderProjectionClient.
class AuthenticatedWebOrderProjectionTransport
    implements WebOrderProjectionTransport {
  const AuthenticatedWebOrderProjectionTransport({
    required this.operations,
    required this.expectedActorUid,
    this.enabled = false,
    this.operationTimeout = const Duration(seconds: 15),
  });
  final ProjectionAuthenticatedOperations operations;
  final String expectedActorUid;
  final bool enabled;
  final Duration operationTimeout;

  Future<void> _checkActor() async {
    if (expectedActorUid.isEmpty ||
        await operations.currentActorUid().timeout(operationTimeout) !=
            expectedActorUid) {
      throw StateError('WEB_ORDER_PROJECTION_AUTH_CHANGED');
    }
  }

  @override
  Future<Map<String, Object?>> claimAndRecord(
    Map<String, Object?> serverInput,
  ) async {
    if (!enabled) throw StateError('WEB_ORDER_PROJECTION_DISABLED');
    if (operationTimeout <= Duration.zero) {
      throw ArgumentError('Invalid timeout');
    }
    const keys = {
      'shopId',
      'orderId',
      'registerId',
      'branchId',
      'sourceVersion',
    };
    if (serverInput.length != keys.length ||
        !keys.every(serverInput.containsKey)) {
      throw ArgumentError('Invalid projection server input');
    }
    // Reuse DTO validation, while keeping actor identity out of server input.
    final request = WebOrderProjectionRequest(
      shopId: serverInput['shopId'] as String,
      orderId: serverInput['orderId'] as String,
      registerId: serverInput['registerId'] as String,
      branchId: serverInput['branchId'] as String,
      sourceVersion: serverInput['sourceVersion'] as String,
      actorUid: expectedActorUid,
    );
    final input = Map<String, Object?>.unmodifiable(request.toServerInput());
    await _checkActor();
    await operations.claim(input).timeout(operationTimeout);
    await _checkActor();
    final result = await operations.record(input).timeout(operationTimeout);
    await _checkActor();
    return result;
  }
}

/// Callable-protocol mapping for a native Shops Firebase bridge. The invoker
/// must already be bound to the issuing Shops project and authenticated session;
/// it must not accept an arbitrary endpoint or use an Accounts API bearer.
/// Names are coordinated but backend exports remain disabled. No production
/// caller constructs this adapter in this branch.
class ShopsProjectionCallableOperations
    implements ProjectionAuthenticatedOperations {
  const ShopsProjectionCallableOperations({
    required this.actor,
    required this.invoke,
  });
  final Future<String?> Function() actor;
  final Future<Map<String, Object?>> Function(
    String callable,
    Map<String, Object?> input,
  )
  invoke;

  @override
  Future<String?> currentActorUid() => actor();

  @override
  Future<void> claim(Map<String, Object?> input) async {
    await invoke('claimPosOnlineOrder', input);
  }

  @override
  Future<Map<String, Object?>> record(Map<String, Object?> input) =>
      invoke('recordPosOrderProjection', input);
}
