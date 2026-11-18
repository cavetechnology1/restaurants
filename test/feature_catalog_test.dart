import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/constants/feature_catalog.dart';

// Match canonical generator line endings without decoding or stripping bytes.
String _catalogChecksum(List<int> bytes) {
  final canonical = <int>[];
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 13 && i + 1 < bytes.length && bytes[i + 1] == 10) {
      continue;
    }
    canonical.add(bytes[i]);
  }
  return sha256.convert(canonical).toString();
}

void main() {
  test('catalog checksum matches canonical LF catalog source bytes', () {
    final catalogBytes = File(
      'lib/core/constants/feature_catalog.dart',
    ).readAsBytesSync();
    final recordedChecksum = File(
      'lib/core/constants/feature_catalog.dart.sha256',
    ).readAsStringSync().trim();
    expect(recordedChecksum, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(
      _catalogChecksum(catalogBytes),
      recordedChecksum,
      reason: 'Canonical LF source bytes must match the reviewed checksum sidecar.',
    );
  });
  test('checksum accepts CRLF only and detects other content changes', () {
    const lf = [97, 10, 98, 10];
    const crlf = [97, 13, 10, 98, 13, 10];
    expect(_catalogChecksum(lf), sha256.convert(lf).toString());
    expect(_catalogChecksum(crlf), _catalogChecksum(lf));
    expect(_catalogChecksum([97, 10, 99, 10]), isNot(_catalogChecksum(lf)));
    expect(_catalogChecksum([97, 13, 98, 10]), isNot(_catalogChecksum(lf)));
  });
  test('checksum preserves BOM and invalid UTF-8 bytes', () {
    const withCrLf = [239, 187, 191, 255, 13, 10];
    const withLf = [239, 187, 191, 255, 10];
    expect(_catalogChecksum(withCrLf), sha256.convert(withLf).toString());
    expect(_catalogChecksum(withCrLf), isNot(_catalogChecksum([10])));
  });
  test(
    'all paid feature labels and descriptions are complete in both languages',
    () {
      expect(featureCatalog.length, 30);
      for (final feature in featureCatalog.values) {
        expect(feature.label('en'), isNot(feature.id));
        expect(feature.label('ar'), isNot(feature.id));
        expect(feature.description('en'), isNotEmpty);
        expect(feature.description('ar'), isNotEmpty);
        for (final dependency in feature.dependencies) {
          expect(featureCatalog.containsKey(dependency), isTrue);
        }
      }
      expect(featureLabel('BRANCHES', 'en'), 'Multiple branches');
      expect(featureLabel('SALES_FUNNEL', 'en'), 'Sales funnel analytics');
      expect(featureLabel('CUSTOM_UNKNOWN_CODE', 'en'), 'Legacy feature');
      expect(featureCatalog['MULTI_EMPLOYEE']!.derived, isTrue);
    },
  );
  test(
    'numeric benefits distinguish local employees, excluded staff and unlimited cloud data',
    () {
      final plan = <String, dynamic>{
        'entitlementVersion': 2,
        'price': 30,
        'localLimits': {'employees': 10},
        'cloudLimits': {
          'staffSeats': 0,
          'products': null,
          'ordersPerMonth': 5000,
        },
      };
      final labels = planAllowanceLabels(plan, 'en');
      expect(labels, contains('Local employees (owner separate): 10'));
      expect(
        labels,
        contains('Cloud staff seats (owner separate): Not included'),
      );
      expect(labels, contains('Cloud products: Unlimited'));
      expect(
        planAllowanceLabels({...plan, 'isTrial': true}, 'en'),
        contains('Local employees (owner separate): 3'),
      );
      expect(
        planAllowanceLabels({'price': 30}, 'en'),
        contains('Local employees (owner separate): Unlimited'),
      );
      expect(
        planAllowanceLabels(
          plan,
          'ar',
        ).every((label) => !label.contains('Cloud')),
        isTrue,
      );
    },
  );
}
