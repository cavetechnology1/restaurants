import 'package:cave_restaurants/core/services/cloud_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> request({
  String installation = '3f2a9c1e-77b4-4d0a-9e1b-0c5d8a6b4f21',
  int local = 7,
  String method = 'cash',
  String? paidAt,
}) => CloudSyncService.duePaymentRequest(
  orderDocId: 'pos_12_20261021',
  installationId: installation,
  localPaymentId: local,
  amount: 15.5,
  method: method,
  userId: 3,
  paidAt: paidAt,
);

void main() {
  test('a till payment names the order, the amount and who took it', () {
    expect(request(), {
      'orderId': 'pos_12_20261021',
      'paymentId': 'pos_3f2a9c1e77b4_7',
      'amount': 15.5,
      'method': 'cash',
      'cashierLocalId': 3,
      'rejectOverpayment': true,
    });
  });

  test(
    'two tills with the same local payment number get different payment IDs',
    () {
      final a = request(installation: 'aaaaaaaa-1111-4111-8111-111111111111');
      final b = request(installation: 'bbbbbbbb-2222-4222-8222-222222222222');
      expect(a['paymentId'], isNot(b['paymentId']));
      expect(
        request()['paymentId'],
        request()['paymentId'],
        reason: 'a retry keeps its ID',
      );
      expect(request(local: 8)['paymentId'], isNot(request()['paymentId']));
    },
  );

  test('the payment ID is always a form the server accepts', () {
    final pattern = RegExp(r'^[A-Za-z0-9_.:-]{6,100}$');
    for (final installation in ['', 'x', '!!!---', 'ñ-ß-€', 'a' * 200]) {
      expect(
        pattern.hasMatch(
          request(installation: installation)['paymentId'] as String,
        ),
        isTrue,
        reason: installation,
      );
    }
  });

  test('the time an offline till took the money is kept, in UTC', () {
    expect(
      request(paidAt: '2026-10-21 09:15:30')['paidAt'],
      '2026-10-21T09:15:30.000Z',
    );
    expect(
      request(paidAt: '2026-10-21T09:15:30Z')['paidAt'],
      '2026-10-21T09:15:30.000Z',
    );
    expect(request(paidAt: 'garbage').containsKey('paidAt'), isFalse);
    expect(
      request(paidAt: '2026-10-21T09:15:30').containsKey('paidAt'),
      isFalse,
    );
    expect(
      request(paidAt: '2026-02-30 09:15:30').containsKey('paidAt'),
      isFalse,
    );
    expect(
      CloudSyncService.parseRecordedUtc(
        '2026-10-21 09:15:30',
      )?.toIso8601String(),
      '2026-10-21T09:15:30.000Z',
    );
    expect(
      CloudSyncService.parseRecordedUtc(
        '2026-10-21T12:15:30+03:00',
      )?.toIso8601String(),
      '2026-10-21T09:15:30.000Z',
    );
    expect(request(paidAt: '').containsKey('paidAt'), isFalse);
    expect(request().containsKey('paidAt'), isFalse);
  });

  test('a payment method is sent in the form the server accepts', () {
    expect(request(method: 'Bank Transfer')['method'], 'bank_transfer');
    expect(request(method: 'CARD')['method'], 'card');
    expect(request(method: '€')['method'], 'other');
  });
}
