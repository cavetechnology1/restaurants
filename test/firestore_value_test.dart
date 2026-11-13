// The REST codec the Shop and Account pages save through: every value type
// survives a round trip, and the update mask names exactly the fields sent.
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/core/utils/firestore_value.dart';

void main() {
  test('plain values round-trip through Firestore REST fields', () {
    final data = <String, dynamic>{
      'name': 'Cave',
      'active': true,
      'count': 13,
      'ratio': 1.5,
      'missing': null,
      'prefixes': ['20', '21'],
      'translations': {
        'en': {'name': 'Cave', 'address': 'Beirut'},
        'ar': {'name': 'كهف'},
      },
      'schedule': {
        'monday': {'isOpen': true, 'open': '09:00'},
      },
    };
    expect(decodeFirestoreFields(encodeFirestoreFields(data)), data);
  });

  test('decodes what the REST API returns', () {
    final fields = {
      'price': {'integerValue': '25'},
      'at': {'timestampValue': '2026-09-27T10:00:00Z'},
      'tags': {'arrayValue': <String, dynamic>{}},
      'config': {'mapValue': <String, dynamic>{}},
    };
    final decoded = decodeFirestoreFields(fields);
    expect(decoded['price'], 25);
    expect(decoded['at'], DateTime.utc(2026, 9, 27, 10));
    expect(decoded['tags'], isEmpty);
    expect(decoded['config'], isEmpty);
  });

  test('DateTime is written as a UTC timestamp', () {
    expect(encodeFirestoreValue(DateTime.utc(2026, 1, 2, 3, 4, 5)), {
      'timestampValue': '2026-01-02T03:04:05.000Z',
    });
  });

  test('update mask lists each field', () {
    expect(
      firestoreUpdateMask(['phoneNumber', 'translations']),
      'updateMask.fieldPaths=phoneNumber&updateMask.fieldPaths=translations',
    );
  });
}
