import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cave_restaurants/core/accounts/cave_accounts_client.dart';
import 'package:cave_restaurants/core/accounts/canonical_account_profile.dart';

Map<String, dynamic> profileProjection() => {
  'version': 1,
  'profile': {
    'displayName': 'Canonical Owner',
    'displayNameAr': 'الاسم المركزي',
    'profileVersion': 3,
    'names': {
      'en': {'first': 'Canonical', 'last': 'Owner'},
    },
    'avatar': {'status': 'unavailable'},
  },
};

CloudSession profileSession(
  DateTime now, {
  Map<String, dynamic> claims = const {},
  String uid = 'synthetic-owner',
  String project = 'restaurants-unconfigured',
  String refresh = 'synthetic-refresh',
}) {
  String encode(Object value) =>
      base64UrlEncode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return CloudSession(
    productUid: uid,
    projectId: project,
    idToken:
        '${encode({'alg': 'synthetic'})}.${encode({
          'aud': 'restaurants-unconfigured',
          'iss': 'https://disabled.invalid',
          'sub': uid,
          'exp': now.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
          'iat': now.millisecondsSinceEpoch ~/ 1000 - 10,
          'auth_time': now.millisecondsSinceEpoch ~/ 1000 - 20,
          'cave_sid': 's' * 43,
          'cave_epoch': 1,
          'firebase': {'sign_in_provider': 'custom'},
          ...claims,
        })}.synthetic',
    refreshToken: refresh,
    expiresAt: now.add(const Duration(hours: 1)),
    email: 'legacy-metadata@example.test',
  );
}

Map<String, dynamic> profileReceipt(
  DateTime now, {
  String uid = 'synthetic-owner',
  int lifetimeMs = 3600000,
}) => {
  'uid': uid,
  'checkedAt': now.millisecondsSinceEpoch,
  'state': 'central-session',
  'expiresAt': now.millisecondsSinceEpoch + lifetimeMs,
};

http.Response profileJson(
  Object value, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json', ...headers},
);

Future<CanonicalAccountProfile?> syntheticProfile({
  DateTime Function()? clock,
  int lifetimeMs = 60000,
}) {
  final now = clock ?? DateTime.now;
  final session = profileSession(now());
  return CanonicalAccountProfileClient(
    now: now,
    clientFactory:
        () => MockClient(
          (request) async => profileJson(
            request.url.path.endsWith('/session-status')
                ? profileReceipt(now(), lifetimeMs: lifetimeMs)
                : profileProjection(),
          ),
        ),
  ).read(currentSession: () async => session);
}
