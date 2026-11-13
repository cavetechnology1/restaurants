import 'package:cave_restaurants/core/services/web_order_projection_store.dart';

/// A future authenticated adapter performs claim then record/replay. No concrete
/// adapter is shipped: backend endpoints and production activation remain off.
abstract interface class WebOrderProjectionTransport {
  Future<Map<String, Object?>> claimAndRecord(Map<String, Object?> serverInput);
}

abstract interface class WebOrderReleaseTransport {
  Future<Map<String, Object?>> release(Map<String, Object?> serverInput);
}

/// Isolated orchestration only. It never calls staffCheckout or changes any
/// economic ledger. A reconnect uses the stored original request; source changes
/// need explicit review instead of silently issuing a different operation.
class WebOrderProjectionClient {
  const WebOrderProjectionClient({
    required this.store,
    required this.transport,
    required this.isCurrentContext,
  });
  final WebOrderProjectionStore store;
  final WebOrderProjectionTransport transport;

  /// Must check authenticated actor, linked shop, enrolled register and branch.
  /// The real adapter must serialize context switches with this operation.
  final Future<bool> Function(WebOrderProjectionRequest) isCurrentContext;

  /// Authorized UI read: raw store.load is not an access-control boundary.
  /// Use inside the shared session gate, then close the view on context change.
  Future<WebOrderReceiptProjection?> loadSaved(
    WebOrderProjectionRequest request,
  ) async {
    if (!await isCurrentContext(request)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    final prepared = await store.recoverPrepared(
      shopId: request.shopId,
      orderId: request.orderId,
      registerId: request.registerId,
      actorUid: request.actorUid,
      branchId: request.branchId,
    );
    if (prepared == null) return null;
    if (prepared.sourceVersion != request.sourceVersion) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    final receipt = await store.load(request.receiptId);
    if (!await isCurrentContext(request)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    return receipt;
  }

  Future<void> release(
    WebOrderProjectionRequest request,
    WebOrderReleaseTransport releaseTransport,
  ) async {
    if (!await isCurrentContext(request)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    await store.prepareRelease(request);
    final response = await releaseTransport
        .release(request.toServerInput())
        .timeout(const Duration(seconds: 15));
    if (!await isCurrentContext(request)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    if (response['replay'] is! bool ||
        response['receipt'] is! Map<String, Object?>) {
      throw StateError('WEB_ORDER_RELEASE_INVALID_RESPONSE');
    }
    await store.recordRelease(
      request,
      response['receipt'] as Map<String, Object?>,
    );
  }

  Future<WebOrderReceiptProjection> record(
    WebOrderProjectionRequest request,
  ) async {
    if (!await isCurrentContext(request)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    await store.prepare(request);
    final result = await transport.claimAndRecord(request.toServerInput());
    if (!await isCurrentContext(request)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    if (result['replay'] is! bool ||
        result['receipt'] is! Map<String, Object?>) {
      throw StateError('WEB_ORDER_PROJECTION_INVALID_RESPONSE');
    }
    return store.recordAcknowledgement(
      request,
      result['receipt'] as Map<String, Object?>,
    );
  }
}
