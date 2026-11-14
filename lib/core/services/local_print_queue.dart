import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Deliberately unwired to hardware and existing receipt paths. A submitted
/// callback is NOT proof of paper. Missing results are permanently ambiguous;
/// only an explicit audited reprint may create another attempt.
enum LocalPrintRole { cashier, kitchen }

class LocalPrintEnvelope {
  const LocalPrintEnvelope(
    this.jobId,
    this.attemptId,
    this.role,
    this.destination,
    this.payload,
  );
  final String jobId, attemptId, destination, payload;
  final LocalPrintRole role;
}

typedef LocalPrintOutput = Future<void> Function(LocalPrintEnvelope envelope);

/// Initial source-only policy: all operations are manager controlled. This is
/// not wired as the ordinary cashier receipt path. Future integration must
/// separately authorize role-scoped job issuance; it must not elevate staff.
/// One main-process database owner is required. The synchronous authorization
/// closure must bind the captured session, not merely report any signed-in user.
class LocalPrintQueue {
  LocalPrintQueue(
    this.db, {
    required this.authorize,
    required Set<String> destinations,
  }) : destinations = Set.unmodifiable(destinations);
  final Set<String> destinations;
  final Database db;
  final bool Function() authorize;
  static final _active = Expando<Set<String>>();
  Set<String> get _inFlight => _active[db] ??= <String>{};
  static const routes = 'local_print_routes_v1';
  static const jobs = 'local_print_jobs_v1';
  static const attempts = 'local_print_attempts_v1';
  static const results = 'local_print_results_v1';

  Future<void> ensureSchema() => db.transaction((tx) async {
    await tx.execute('''CREATE TABLE IF NOT EXISTS $routes(
      revision INTEGER PRIMARY KEY AUTOINCREMENT, role TEXT NOT NULL,
      destination TEXT NOT NULL, actor_id INTEGER NOT NULL)''');
    await tx.execute(
      '''CREATE TABLE IF NOT EXISTS $jobs(
      job_id TEXT PRIMARY KEY, role TEXT NOT NULL, route_revision INTEGER NOT NULL,
      destination TEXT NOT NULL, payload TEXT NOT NULL, actor_id INTEGER NOT NULL)''',
    );
    await tx.execute(
      '''CREATE TABLE IF NOT EXISTS $attempts(
      attempt_id TEXT PRIMARY KEY, job_id TEXT NOT NULL, predecessor TEXT NOT NULL UNIQUE,
      reason TEXT NOT NULL, actor_id INTEGER NOT NULL, created_at TEXT NOT NULL)''',
    );
    await tx.execute('''CREATE TABLE IF NOT EXISTS $results(
      attempt_id TEXT PRIMARY KEY, status TEXT NOT NULL,
      created_at TEXT NOT NULL)''');
    for (final table in [routes, jobs, attempts, results]) {
      for (final action in ['UPDATE', 'DELETE']) {
        await tx.execute(
          '''CREATE TRIGGER IF NOT EXISTS ${table}_${action.toLowerCase()}
          BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'Immutable print audit'); END''',
        );
      }
    }
  });

  static void _text(String value, int max) {
    if (value.trim().isEmpty ||
        value.length > max ||
        value.contains('\u0000')) {
      throw ArgumentError('Invalid print value');
    }
  }

  Future<void> _actor(DatabaseExecutor tx, int actorId) async {
    if (!authorize()) throw StateError('Print session changed');
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.length != 1 ||
        !['owner', 'manager'].contains(rows.single['role'])) {
      throw StateError('Print manager required');
    }
    if (!authorize()) throw StateError('Print session changed');
  }

  Future<void> selectDestination({
    required int actorId,
    required LocalPrintRole role,
    required String destination,
  }) async {
    _text(destination, 512);
    if (!destinations.contains(destination)) {
      throw ArgumentError('Printer is not in the explicit local catalog');
    }
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      await tx.insert(routes, {
        'role': role.name,
        'destination': destination,
        'actor_id': actorId,
      });
      await _actor(tx, actorId);
    });
  }

  /// Stable logical identity is supplied by the trusted caller, never a table
  /// label or a newly generated key on retry. Payload is opaque printable data,
  /// not executable commands. Frozen route changes affect future jobs only.
  Future<void> enqueue({
    required int actorId,
    required String jobId,
    required LocalPrintRole role,
    required String payload,
  }) async {
    _text(jobId, 160);
    _text(payload, 131072);
    if (utf8.encode(payload).length > 131072) {
      throw ArgumentError('Print payload too large');
    }
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      final prior = await tx.query(jobs, where: 'job_id=?', whereArgs: [jobId]);
      if (prior.isNotEmpty) {
        if (prior.single['role'] != role.name ||
            prior.single['payload'] != payload ||
            prior.single['actor_id'] != actorId) {
          throw StateError('Logical print identity conflict');
        }
        return;
      }
      final config = await tx.query(
        routes,
        where: 'role=?',
        whereArgs: [role.name],
        orderBy: 'revision DESC',
        limit: 1,
      );
      if (config.isEmpty) throw StateError('No explicit printer selection');
      await tx.insert(jobs, {
        'job_id': jobId,
        'role': role.name,
        'route_revision': config.single['revision'],
        'destination': config.single['destination'],
        'payload': payload,
        'actor_id': actorId,
      });
      await _actor(tx, actorId);
    });
  }

  /// No polling, automatic retry, fallback destination or hardware discovery.
  /// priorAttempt is required for each reviewed reprint. Its unique successor
  /// prevents repeated clicks/requests from spending the same review twice.
  Future<void> attempt({
    required int actorId,
    required String jobId,
    required String attemptId,
    required LocalPrintOutput output,
    String? priorAttempt,
    String reason = '',
    bool acknowledgePossibleDuplicate = false,
  }) async {
    _text(attemptId, 160);
    _text(jobId, 160);
    if (priorAttempt != null) {
      if (!acknowledgePossibleDuplicate) {
        throw StateError(
          'Reprint may duplicate physical output; acknowledgment required',
        );
      }
      _text(priorAttempt, 160);
      _text(reason, 1000);
    }
    if (!_inFlight.add(jobId)) throw StateError('Print attempt in progress');
    try {
      await ensureSchema();
      final envelope = await db.transaction((tx) async {
        await _actor(tx, actorId);
        final row = await tx.query(jobs, where: 'job_id=?', whereArgs: [jobId]);
        if (row.length != 1) throw StateError('Print job missing');
        if (!destinations.contains(row.single['destination'])) {
          throw StateError('Frozen printer no longer available; no fallback');
        }
        final previous = await tx.query(
          attempts,
          where: 'job_id=?',
          whereArgs: [jobId],
        );
        if (priorAttempt == null && previous.isNotEmpty) {
          throw StateError('Output uncertain; explicit review required');
        }
        if (priorAttempt != null &&
            !previous.any((r) => r['attempt_id'] == priorAttempt)) {
          throw StateError('Original attempt missing');
        }
        await tx.insert(attempts, {
          'attempt_id': attemptId,
          'job_id': jobId,
          'predecessor':
              priorAttempt == null ? 'job:$jobId' : 'attempt:$priorAttempt',
          'reason': reason,
          'actor_id': actorId,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        });
        await _actor(tx, actorId);
        final r = row.single;
        return LocalPrintEnvelope(
          jobId,
          attemptId,
          LocalPrintRole.values.byName(r['role'] as String),
          r['destination'] as String,
          r['payload'] as String,
        );
      });
      // Crash here leaves a durable unknown attempt. Never infer no output.
      await _actor(db, actorId);
      if (!authorize()) throw StateError('Print session changed');
      try {
        await output(envelope);
      } catch (_) {
        // Callback may have emitted before throwing: retain unknown.
        rethrow;
      }
      // Record observed submission even if the UI session changed after output.
      // This is an outcome audit, not authority to emit another document.
      await db.insert(results, {
        'attempt_id': attemptId,
        'status': 'submitted_not_confirmed',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    } finally {
      _inFlight.remove(jobId);
    }
  }

  Future<Map<LocalPrintRole, String>> latestRoutes({
    required int actorId,
  }) async {
    await ensureSchema();
    return db.transaction((tx) async {
      await _actor(tx, actorId);
      final rows = await tx.rawQuery(
        'SELECT r.* FROM $routes r JOIN (SELECT role,MAX(revision) AS revision FROM $routes GROUP BY role) latest ON latest.revision=r.revision',
      );
      await _actor(tx, actorId);
      return Map.unmodifiable({
        for (final r in rows)
          LocalPrintRole.values.byName(r['role'] as String):
              r['destination'] as String,
      });
    });
  }

  Future<List<Map<String, Object?>>> review({
    required int actorId,
    int limit = 100,
    int offset = 0,
  }) async {
    if (limit < 1 || limit > 200 || offset < 0) {
      throw ArgumentError('Invalid print review page');
    }
    await ensureSchema();
    return db.transaction((tx) async {
      await _actor(tx, actorId);
      final rows = await tx.rawQuery(
        '''SELECT j.job_id,j.role,j.destination,j.payload,
        a.attempt_id,a.predecessor,a.reason,a.actor_id AS attempted_by,
        COALESCE(r.status,CASE WHEN a.attempt_id IS NULL THEN 'queued' ELSE 'unknown' END) AS status
        FROM $jobs j LEFT JOIN $attempts a ON a.job_id=j.job_id
        LEFT JOIN $results r ON r.attempt_id=a.attempt_id ORDER BY j.job_id,a.created_at,a.attempt_id LIMIT ? OFFSET ?''',
        [limit, offset],
      );
      await _actor(tx, actorId);
      return rows;
    });
  }
}
