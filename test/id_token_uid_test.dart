import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/services/cloud_sync_service.dart';

String _jwt(Map<String, dynamic> payload) {
  String enc(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${enc({'alg': 'RS256'})}.${enc(payload)}.sig';
}

void main() {
  test('reads user_id from a Firebase id token payload', () {
    expect(CloudSyncService.uidFromIdToken(_jwt({'user_id': 'abc123', 'sub': 'abc123'})), 'abc123');
  });

  test('falls back to sub when user_id is absent', () {
    expect(CloudSyncService.uidFromIdToken(_jwt({'sub': 'xyz'})), 'xyz');
  });

  test('returns null for malformed tokens instead of throwing', () {
    expect(CloudSyncService.uidFromIdToken('not-a-jwt'), isNull);
    expect(CloudSyncService.uidFromIdToken('a.b.c'), isNull);
  });
}
