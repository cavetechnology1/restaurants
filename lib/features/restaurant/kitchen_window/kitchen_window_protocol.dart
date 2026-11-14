import 'dart:convert';
import 'dart:ui';

const kitchenWindowType = 'local_kitchen_window';

class KitchenWindowArgs {
  const KitchenWindowArgs(
    this.token,
    this.staffName,
    this.bounds, {
    this.language = 'en',
  });
  final String token, staffName, language;
  final Rect? bounds;
  String get channel => 'cave_restaurants/local_kitchen/$token';
  String encode() => jsonEncode({
    'type': kitchenWindowType,
    'token': token,
    'staff': staffName,
    'language': language,
    if (bounds != null)
      'bounds': [bounds!.left, bounds!.top, bounds!.width, bounds!.height],
  });
  static bool recognizes(String raw) {
    try {
      return (jsonDecode(raw) as Map)['type'] == kitchenWindowType;
    } catch (_) {
      return false;
    }
  }

  factory KitchenWindowArgs.decode(String raw) {
    if (raw.length > 4096) {
      throw const FormatException('Window arguments too large');
    }
    final j = jsonDecode(raw) as Map;
    if (j['type'] != kitchenWindowType ||
        j['token'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(j['token']) ||
        j['staff'] is! String ||
        (j['staff'] as String).length > 256 ||
        !['en', 'ar'].contains(j['language'] ?? 'en')) {
      throw const FormatException('Invalid kitchen window');
    }
    Rect? bounds;
    if (j['bounds'] != null) {
      final b = j['bounds'];
      if (b is! List ||
          b.length != 4 ||
          b.any((x) => x is! num || !x.isFinite || x.abs() > 100000) ||
          b[2] < 320 ||
          b[3] < 240) {
        throw const FormatException('Invalid bounds');
      }
      bounds = Rect.fromLTWH(
        (b[0] as num).toDouble(),
        (b[1] as num).toDouble(),
        (b[2] as num).toDouble(),
        (b[3] as num).toDouble(),
      );
    }
    return KitchenWindowArgs(
      j['token'],
      j['staff'],
      bounds,
      language: j['language'] ?? 'en',
    );
  }
}

/// Main-engine authority. The child supplies no identity, role, DB path or SQL.
class KitchenWindowGateway {
  KitchenWindowGateway({
    required this.token,
    required this.authorized,
    required this.read,
    required this.transition,
    this.canAdvance = false,
  });
  final String token;
  final bool canAdvance;
  final bool Function() authorized;
  final Future<List<Map<String, Object?>>> Function() read;
  final Future<void> Function(
    String operation,
    String ticket,
    int version,
    String status,
  )
  transition;
  bool closed = false, _busy = false;
  bool get valid {
    if (closed) return false;
    try {
      return authorized();
    } catch (_) {
      closed = true;
      return false;
    }
  }

  void lock() {
    closed = true;
  }

  Future<Map<String, Object?>> handle(String method, Object? arguments) async {
    if (!valid) {
      lock();
      return const {'locked': true};
    }
    if (arguments is! String || arguments.length > 4096) {
      throw const FormatException('Invalid command');
    }
    final j = jsonDecode(arguments);
    if (j is! Map || j['token'] != token) {
      throw const FormatException('Wrong binding');
    }
    if (method == 'list') {
      if (j.keys.any((k) => k != 'token')) {
        throw const FormatException('Unexpected fields');
      }
      final rows = await read();
      if (!valid) {
        lock();
        return const {'locked': true};
      }
      return {
        'locked': false,
        'tickets': rows.take(200).toList(),
        'overflow': rows.length > 200,
        'canAdvance': canAdvance,
      };
    }
    if (method != 'advance' ||
        j.keys.any(
          (k) =>
              ![
                'token',
                'operation',
                'ticket',
                'version',
                'status',
              ].contains(k),
        ) ||
        j['operation'] is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(j['operation']) ||
        j['ticket'] is! String ||
        (j['ticket'] as String).isEmpty ||
        (j['ticket'] as String).length > 160 ||
        j['version'] is! int ||
        j['version'] < 1 ||
        j['version'] > 9007199254740990 ||
        !['preparing', 'ready', 'served'].contains(j['status'])) {
      throw const FormatException('Invalid kitchen command');
    }
    if (!canAdvance) throw StateError('Kitchen status permission required');
    if (_busy) throw StateError('Kitchen operation pending');
    _busy = true;
    try {
      if (!valid) throw StateError('Session changed');
      await transition(j['operation'], j['ticket'], j['version'], j['status']);
      if (!valid) {
        lock();
        return const {'locked': true};
      }
      return const {'locked': false, 'ok': true};
    } finally {
      _busy = false;
    }
  }
}

/// A nonempty native window argument belongs to a secondary engine, even if
/// malformed or unknown. Such an engine must never become a second till.
/// Native plugin lookup failure is handled separately by the caller.
Future<bool> dispatchSecondaryWindowArguments(
  String raw, {
  required Future<void> Function(KitchenWindowArgs) kitchen,
  required Future<bool> Function(String) customer,
  required void Function() rejected,
}) async {
  if (raw.isEmpty) return false;
  try {
    if (KitchenWindowArgs.recognizes(raw)) {
      await kitchen(KitchenWindowArgs.decode(raw));
    } else if (!await customer(raw)) {
      rejected();
    }
  } catch (_) {
    rejected();
  }
  return true;
}

/// Bounded DTO copy before rendering. Reject malformed nested data, not just
/// the outer list; no widget may dereference unvalidated IPC fields.
List<Map<String, dynamic>> validateKitchenWindowTickets(Object? value) {
  if (value is! List || value.length > 200) {
    throw const FormatException('Invalid ticket list');
  }
  bool text(Object? v, int max) =>
      v is String && v.length <= max && !v.contains('\u0000');
  final out = <Map<String, dynamic>>[];
  var totalLines = 0;
  for (final t in value) {
    if (t is! Map ||
        !text(t['id'], 160) ||
        (t['id'] as String).isEmpty ||
        t['version'] is! int ||
        t['version'] < 1 ||
        t['version'] > 9007199254740990 ||
        !text(t['table'], 2000) ||
        !text(t['note'], 2000) ||
        ![
          'queued',
          'preparing',
          'ready',
          'served',
          'cancelled',
        ].contains(t['status']) ||
        t['lines'] is! List) {
      throw const FormatException('Invalid ticket');
    }
    final lines = t['lines'] as List;
    totalLines += lines.length;
    if (lines.length > 1000 || totalLines > 5000) {
      throw const FormatException('Too many ticket lines');
    }
    final copied = <Map<String, Object?>>[];
    for (final l in lines) {
      if (l is! Map ||
          !text(l['name'], 2000) ||
          !text(l['note'], 2000) ||
          l['quantity'] is! num ||
          !l['quantity'].isFinite ||
          l['quantity'] <= 0 ||
          l['quantity'] > 9007199254) {
        throw const FormatException('Invalid ticket line');
      }
      copied.add({
        'name': l['name'],
        'note': l['note'],
        'quantity': l['quantity'],
      });
    }
    out.add({
      'id': t['id'],
      'version': t['version'],
      'table': t['table'],
      'note': t['note'],
      'status': t['status'],
      'lines': List.unmodifiable(copied),
    });
  }
  return List.unmodifiable(out);
}
