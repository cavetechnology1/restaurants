part of 'legacy_shops_protocol.dart';

/// Unwired native bridge. Uses only the existing Shops Firebase origin and its
/// authenticated product token. Backend admission is authoritative; local JWT
/// inspection is a context precondition, not authentication. No production
/// route constructs this class, and dispatch is disabled by default.
class NativeShopsProjectionOperations
    implements ProjectionAuthenticatedOperations, WebOrderReleaseTransport {
  NativeShopsProjectionOperations({
    required this.cloud,
    required this.request,
    this.qualified = false,
  }) : _accountsGeneration = cloud._accountsGeneration,
       _legacyGeneration = LegacyShopsProtocol._legacyCredentialsGeneration,
       _sessionRevision = CaveAccountsClient.sessionRevisionFor(
         LegacyShopsProtocol._projectId,
       ),
       _database = cloud._db.db;
  final int _accountsGeneration, _legacyGeneration, _sessionRevision;
  final Object _database;
  String? _credentialRevision;
  bool _hasCredentialRevision = false;
  final LegacyShopsProtocol cloud;
  final WebOrderProjectionRequest request;
  final bool qualified;

  void _checkSession() {
    if (_accountsGeneration != cloud._accountsGeneration ||
        _legacyGeneration != LegacyShopsProtocol._legacyCredentialsGeneration ||
        _sessionRevision !=
            CaveAccountsClient.sessionRevisionFor(
              LegacyShopsProtocol._projectId,
            ) ||
        !identical(_database, cloud._db.db)) {
      throw StateError('WEB_ORDER_PROJECTION_SESSION_CHANGED');
    }
  }

  Future<String> _token() async {
    if (!qualified) throw StateError('WEB_ORDER_PROJECTION_DISABLED');
    _checkSession();
    final token = await cloud._getValidToken();
    _checkSession();
    final revision = await cloud._prefs.getString(
      SecretStore.credentialRevisionKey,
    );
    if (_hasCredentialRevision && revision != _credentialRevision) {
      throw StateError('WEB_ORDER_PROJECTION_SESSION_CHANGED');
    }
    _credentialRevision = revision;
    _hasCredentialRevision = true;
    if (token == null ||
        LegacyShopsProtocol.uidFromIdToken(token) != request.actorUid ||
        await cloud.getLinkedShopId() != request.shopId ||
        (await ThisBranch.load())?.id != request.branchId ||
        await cloud._prefs.getString('till_id') != request.registerId) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    return token;
  }

  @override
  Future<String?> currentActorUid() async =>
      LegacyShopsProtocol.uidFromIdToken(await _token());

  Future<Map<String, Object?>> _invoke(
    String callable,
    Map<String, Object?> input,
  ) async {
    final expected = request.toServerInput();
    if (input.length != expected.length ||
        expected.entries.any((e) => input[e.key] != e.value)) {
      throw StateError('WEB_ORDER_PROJECTION_CONTEXT_CHANGED');
    }
    final token = await _token();
    // Capture the verified token rather than refreshing a different actor
    // between the scope check and request dispatch.
    final response = await cloud._post(
      Uri.parse('${LegacyShopsProtocol._functionsBase}/$callable'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      },
      body: jsonEncode({'data': expected}),
    );
    await _token();
    final body = jsonDecode(response.body);
    if (response.statusCode != 200 ||
        body is! Map ||
        body['error'] != null ||
        body['result'] is! Map) {
      throw StateError('WEB_ORDER_PROJECTION_CALL_FAILED');
    }
    return Map<String, Object?>.from(body['result'] as Map);
  }

  @override
  Future<void> claim(Map<String, Object?> input) async {
    await _invoke('claimPosOnlineOrder', input);
  }

  @override
  Future<Map<String, Object?>> record(Map<String, Object?> input) =>
      _invoke('recordPosOrderProjection', input);
  @override
  Future<Map<String, Object?>> release(Map<String, Object?> input) =>
      _invoke('releasePosOnlineOrder', input);
}
