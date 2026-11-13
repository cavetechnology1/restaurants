// The shop's Whish details as the till uses them: offered only when
// there's a number or a QR on this computer, and saved without the local
// path leaking into the Cave shop.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/services/whish_settings.dart';

void main() {
  test('the till offers Whish only when it has something to show', () {
    expect(const WhishSettings().usableAtTill, isFalse);
    expect(const WhishSettings(enabled: true).usableAtTill, isFalse);
    expect(const WhishSettings(enabled: false, phone: '70 123 456').usableAtTill, isFalse);
    expect(const WhishSettings(enabled: true, phone: '70 123 456').usableAtTill, isTrue);
  });

  test('a QR counts only when the file is really on this computer', () {
    final tmp = File('${Directory.systemTemp.path}/whish_qr_test.png')..writeAsBytesSync([1, 2, 3]);
    addTearDown(() => tmp.deleteSync());
    expect(WhishSettings(enabled: true, qrLocalPath: tmp.path).usableAtTill, isTrue);
    expect(const WhishSettings(enabled: true, qrLocalPath: '/nope/qr.png').usableAtTill, isFalse);
  });

  test('from the Cave shop and back, without the local path', () {
    final s = WhishSettings.fromCloud({
      'enabled': true,
      'phone': '+961 70 123 456',
      'qrImageUrl': 'https://x/qr.png',
      'paymentLink': 'https://whish.money/pay/x',
    }, qrLocalPath: '/tmp/qr.png');
    expect(s.qrLocalPath, '/tmp/qr.png');
    expect(s.toCloud(), {
      'enabled': true,
      'phone': '+961 70 123 456',
      'qrImageUrl': 'https://x/qr.png',
      'paymentLink': 'https://whish.money/pay/x',
    });
  });
}
