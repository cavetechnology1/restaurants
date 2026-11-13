/// Converts between plain Dart values and the Firestore REST API's typed
/// value JSON ({"stringValue": ...}, {"mapValue": {"fields": ...}}, ...).
/// Used where a whole document is read or written through the REST API
/// (the shop and account editors), instead of hand-building each field.
library;

/// A REST document's `fields` → plain Dart map.
Map<String, dynamic> decodeFirestoreFields(Map<String, dynamic>? fields) => {
  for (final e in (fields ?? const {}).entries)
    e.key: decodeFirestoreValue(e.value),
};

dynamic decodeFirestoreValue(dynamic value) {
  if (value is! Map) return null;
  if (value.containsKey('stringValue')) return value['stringValue'] as String;
  if (value.containsKey('booleanValue')) return value['booleanValue'] as bool;
  if (value.containsKey('integerValue')) {
    return int.tryParse('${value['integerValue']}');
  }
  if (value.containsKey('doubleValue')) {
    return (value['doubleValue'] as num).toDouble();
  }
  if (value.containsKey('timestampValue')) {
    return DateTime.tryParse(value['timestampValue'] as String);
  }
  if (value.containsKey('nullValue')) return null;
  if (value.containsKey('mapValue')) {
    return decodeFirestoreFields(
      (value['mapValue'] as Map)['fields'] as Map<String, dynamic>?,
    );
  }
  if (value.containsKey('arrayValue')) {
    final values = (value['arrayValue'] as Map)['values'] as List? ?? const [];
    return [for (final v in values) decodeFirestoreValue(v)];
  }
  return null;
}

/// Plain Dart map → a REST document's `fields`.
Map<String, dynamic> encodeFirestoreFields(Map<String, dynamic> data) => {
  for (final e in data.entries) e.key: encodeFirestoreValue(e.value),
};

Map<String, dynamic> encodeFirestoreValue(dynamic value) {
  if (value == null) return {'nullValue': null};
  if (value is String) return {'stringValue': value};
  if (value is bool) return {'booleanValue': value};
  if (value is int) return {'integerValue': '$value'};
  if (value is double) return {'doubleValue': value};
  if (value is DateTime) {
    return {'timestampValue': value.toUtc().toIso8601String()};
  }
  if (value is Map) {
    return {
      'mapValue': {
        'fields': encodeFirestoreFields(Map<String, dynamic>.from(value)),
      },
    };
  }
  if (value is Iterable) {
    return {
      'arrayValue': {
        'values': [for (final v in value) encodeFirestoreValue(v)],
      },
    };
  }
  throw ArgumentError('Unsupported Firestore value: ${value.runtimeType}');
}

/// The `updateMask.fieldPaths=...` query for [fields] - only these
/// top-level fields are replaced, the rest of the document is untouched.
String firestoreUpdateMask(Iterable<String> fields) => fields
    .map((f) => 'updateMask.fieldPaths=${Uri.encodeQueryComponent(f)}')
    .join('&');
