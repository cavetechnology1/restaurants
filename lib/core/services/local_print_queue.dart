import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../auth/permissions.dart';

/// Explicit output uses a reviewed exact-device adapter. Existing receipt
/// paths remain unchanged. A submitted
/// callback is NOT proof of paper. Missing results are permanently ambiguous;
/// only an explicit audited reprint may create another attempt.
enum LocalPrintRole { cashier, kitchen }

enum KitchenPrintDisposition {
  boardOnly,
  queued,
  attemptedUnknown,
  submitted,
  canceled,
}

class KitchenPrintStatus {
  const KitchenPrintStatus(
    this.disposition, {
    this.jobId,
    this.destination,
    this.attemptId,
  });
  final KitchenPrintDisposition disposition;
  final String? jobId, destination, attemptId;
}

class LocalPrintEnvelope {
  const LocalPrintEnvelope(
    this.jobId,
    this.attemptId,
    this.role,
    this.destination,
    this.payload, {
    this.authorizeOutput,
  });
  final String jobId, attemptId, destination, payload;
  final LocalPrintRole role;

  /// Ephemeral capability, never serialized. Exact adapters must invoke this
  /// after their awaited preparation immediately before physical submission.
  final Future<void> Function()? authorizeOutput;
}

typedef LocalPrintOutput = Future<void> Function(LocalPrintEnvelope envelope);

/// Configuration, arbitrary-job issuance and reviewed reprints are manager
/// controlled. Selling staff may first-print only atomically linked immutable
/// kitchen tickets. Captured-session checks guard every durable attempt.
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

  static const kitchenLinks = 'local_kitchen_print_links_v1';
  Future<void> ensureSchema() => db.transaction(ensureSchemaOn);
  static Future<void> ensureSchemaOn(DatabaseExecutor tx) async {
    await tx.execute('''CREATE TABLE IF NOT EXISTS $routes(
      revision INTEGER PRIMARY KEY AUTOINCREMENT, role TEXT NOT NULL,
      destination TEXT NOT NULL, actor_id INTEGER NOT NULL)''');
    final routeColumns = await tx.rawQuery('PRAGMA table_info($routes)');
    if (!routeColumns.any((c) => c['name'] == 'enabled')) {
      await tx.execute(
        'ALTER TABLE $routes ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1))',
      );
    }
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
    await tx.execute('''CREATE TABLE IF NOT EXISTS $kitchenLinks(
      ticket_id TEXT PRIMARY KEY, job_id TEXT UNIQUE)''');
    for (final table in [routes, jobs, attempts, results, kitchenLinks]) {
      for (final action in ['UPDATE', 'DELETE']) {
        await tx.execute(
          '''CREATE TRIGGER IF NOT EXISTS ${table}_${action.toLowerCase()}
          BEFORE $action ON $table BEGIN SELECT RAISE(ABORT,'Immutable print audit'); END''',
        );
      }
    }
  }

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

  static Future<String> _kitchenPayload(
    DatabaseExecutor tx,
    String ticketId,
  ) async {
    final rows = await tx.query(
      'local_kitchen_tickets_v1',
      where: 'ticket_id=?',
      whereArgs: [ticketId],
    );
    if (rows.length != 1) throw StateError('Kitchen ticket missing');
    final lines = await tx.query(
      'local_kitchen_lines_v1',
      where: 'ticket_id=?',
      whereArgs: [ticketId],
      orderBy: 'line_id',
    );
    if (lines.isEmpty) throw StateError('Kitchen lines missing');
    final t = rows.single;
    return jsonEncode({
      'version': 1,
      'type': 'local_kitchen_ticket',
      'ticketId': ticketId,
      'billId': t['bill_id'],
      'revision': t['revision'],
      'table': t['table_label'],
      'note': t['note'],
      'actorId': t['actor_id'],
      'createdAt': t['created_at'],
      'lines': [
        for (final l in lines)
          {
            'lineId': l['line_id'],
            'productId': l['product_id'],
            'name': l['name'],
            'note': l['note'],
            'quantityMicros': l['quantity_micros'],
          },
      ],
    });
  }

  /// Called only within the new-ticket transaction. A null link permanently
  /// records board-only dispatch; later configuration never prints old food.
  static Future<void> freezeKitchenTicketOn(
    DatabaseExecutor tx,
    String ticketId,
  ) async {
    final ticket = await tx.query(
      'local_kitchen_tickets_v1',
      where: 'ticket_id=?',
      whereArgs: [ticketId],
    );
    if (ticket.length != 1) throw StateError('Kitchen ticket missing');
    final actorId = ticket.single['actor_id'] as int;
    final actor = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (actor.length != 1 ||
        !roleCan(actor.single['role'] as String?, Permission.sell)) {
      throw StateError('Kitchen print issue denied');
    }
    final prior = await tx.query(
      kitchenLinks,
      where: 'ticket_id=?',
      whereArgs: [ticketId],
    );
    if (prior.isNotEmpty) throw StateError('Kitchen print link already frozen');
    final config = await tx.query(
      routes,
      where: 'role=?',
      whereArgs: ['kitchen'],
      orderBy: 'revision DESC',
      limit: 1,
    );
    String? jobId;
    if (config.isNotEmpty && config.single['enabled'] == 1) {
      final payload = await _kitchenPayload(tx, ticketId);
      if (utf8.encode(payload).length > 131072) {
        throw StateError('Kitchen print payload too large');
      }
      jobId = 'kitchen:$ticketId';
      await tx.insert(jobs, {
        'job_id': jobId,
        'role': 'kitchen',
        'route_revision': config.single['revision'],
        'destination': config.single['destination'],
        'payload': payload,
        'actor_id': actorId,
      });
    }
    await tx.insert(kitchenLinks, {'ticket_id': ticketId, 'job_id': jobId});
  }

  Future<void> _sellingActor(DatabaseExecutor tx, int actorId) async {
    if (!authorize()) throw StateError('Print session changed');
    final rows = await tx.query(
      'users',
      where: 'id=? AND is_active=1',
      whereArgs: [actorId],
    );
    if (rows.length != 1 ||
        !roleCan(rows.single['role'] as String?, Permission.sell)) {
      throw StateError('Kitchen print denied');
    }
    if (!authorize()) throw StateError('Print session changed');
  }

  Future<void> _trustedKitchenJob(DatabaseExecutor tx, String jobId) async {
    final links = await tx.query(
      kitchenLinks,
      where: 'job_id=?',
      whereArgs: [jobId],
    );
    if (links.length != 1) throw StateError('Not a trusted kitchen print job');
    final id = links.single['ticket_id'] as String;
    final job = await tx.query(jobs, where: 'job_id=?', whereArgs: [jobId]);
    if (job.length != 1 ||
        job.single['role'] != 'kitchen' ||
        job.single['payload'] != await _kitchenPayload(tx, id)) {
      throw StateError('Kitchen print identity conflict');
    }
    final status = await tx.query(
      'local_kitchen_status_v1',
      where: 'ticket_id=?',
      whereArgs: [id],
      orderBy: 'version DESC',
      limit: 1,
    );
    if (status.isEmpty || status.single['status'] == 'cancelled') {
      throw StateError('Kitchen ticket cancelled or invalid');
    }
  }

  /// Bounded read for the board; submitted means callback returned, not paper.
  Future<KitchenPrintStatus> kitchenStatus({
    required int actorId,
    required String ticketId,
  }) async {
    _text(ticketId, 160);
    await ensureSchema();
    return db.transaction((tx) async {
      await _sellingActor(tx, actorId);
      await _kitchenPayload(
        tx,
        ticketId,
      ); // Reject nonexistent/invalid tickets.
      final statuses = await tx.query(
        'local_kitchen_status_v1',
        where: 'ticket_id=?',
        whereArgs: [ticketId],
        orderBy: 'version DESC',
        limit: 1,
      );
      if (statuses.isEmpty) throw StateError('Kitchen status missing');
      final link = await tx.query(
        kitchenLinks,
        where: 'ticket_id=?',
        whereArgs: [ticketId],
      );
      final jobId = link.isEmpty ? null : link.single['job_id'] as String?;
      final canceled = statuses.single['status'] == 'cancelled';
      KitchenPrintStatus result;
      if (jobId == null) {
        result = KitchenPrintStatus(
          canceled
              ? KitchenPrintDisposition.canceled
              : KitchenPrintDisposition.boardOnly,
        );
      } else {
        final job = await tx.query(jobs, where: 'job_id=?', whereArgs: [jobId]);
        if (job.length != 1 ||
            job.single['payload'] != await _kitchenPayload(tx, ticketId)) {
          throw StateError('Kitchen print identity conflict');
        }
        final latest = await tx.rawQuery(
          '''SELECT a.*,r.status FROM $attempts a LEFT JOIN $results r ON a.attempt_id=r.attempt_id
          WHERE a.job_id=? AND NOT EXISTS(SELECT 1 FROM $attempts b WHERE b.predecessor='attempt:'||a.attempt_id)''',
          [jobId],
        );
        if (latest.length > 1) throw StateError('Invalid print attempt chain');
        result = KitchenPrintStatus(
          canceled
              ? KitchenPrintDisposition.canceled
              : latest.isEmpty
              ? KitchenPrintDisposition.queued
              : latest.single['status'] == 'submitted_not_confirmed'
              ? KitchenPrintDisposition.submitted
              : KitchenPrintDisposition.attemptedUnknown,
          jobId: jobId,
          destination: job.single['destination'] as String,
          attemptId:
              latest.isEmpty ? null : latest.single['attempt_id'] as String,
        );
      }
      await _sellingActor(tx, actorId);
      return result;
    });
  }

  /// Current selling staff may issue only the first attempt of a trusted job.
  /// An existing attempt (including crash/unknown) requires manager review.
  Future<void> initialKitchenAttempt({
    required int actorId,
    required String ticketId,
    required String attemptId,
    required LocalPrintOutput output,
  }) async {
    _text(ticketId, 160);
    await _attempt(
      actorId: actorId,
      jobId: 'kitchen:$ticketId',
      attemptId: attemptId,
      output: output,
      trustedKitchen: true,
    );
  }

  /// Append an explicit disabled route. Existing jobs keep their frozen device.
  Future<void> clearDestination({
    required int actorId,
    required LocalPrintRole role,
  }) async {
    await ensureSchema();
    await db.transaction((tx) async {
      await _actor(tx, actorId);
      await tx.insert(routes, {
        'role': role.name,
        'destination': '',
        'actor_id': actorId,
        'enabled': 0,
      });
      await _actor(tx, actorId);
    });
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
      if (config.isEmpty || config.single['enabled'] != 1) {
        throw StateError('No explicit printer selection');
      }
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
  }) => _attempt(
    actorId: actorId,
    jobId: jobId,
    attemptId: attemptId,
    output: output,
    priorAttempt: priorAttempt,
    reason: reason,
    acknowledgePossibleDuplicate: acknowledgePossibleDuplicate,
  );

  Future<void> _authorizeOutput(
    int actorId,
    String jobId,
    bool trustedKitchen,
  ) async {
    await (trustedKitchen ? _sellingActor(db, actorId) : _actor(db, actorId));
    if (trustedKitchen ||
        (await db.query(
          kitchenLinks,
          where: 'job_id=?',
          whereArgs: [jobId],
        )).isNotEmpty) {
      await _trustedKitchenJob(db, jobId);
    }
    await (trustedKitchen ? _sellingActor(db, actorId) : _actor(db, actorId));
  }

  Future<void> _attempt({
    required int actorId,
    required String jobId,
    required String attemptId,
    required LocalPrintOutput output,
    String? priorAttempt,
    String reason = '',
    bool acknowledgePossibleDuplicate = false,
    bool trustedKitchen = false,
  }) async {
    _text(attemptId, 160);
    _text(jobId, 180);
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
        await (trustedKitchen
            ? _sellingActor(tx, actorId)
            : _actor(tx, actorId));
        if (trustedKitchen ||
            (await tx.query(
              kitchenLinks,
              where: 'job_id=?',
              whereArgs: [jobId],
            )).isNotEmpty) {
          await _trustedKitchenJob(tx, jobId);
        }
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
        await (trustedKitchen
            ? _sellingActor(tx, actorId)
            : _actor(tx, actorId));
        final r = row.single;
        return LocalPrintEnvelope(
          jobId,
          attemptId,
          LocalPrintRole.values.byName(r['role'] as String),
          r['destination'] as String,
          r['payload'] as String,
          authorizeOutput:
              () => _authorizeOutput(actorId, jobId, trustedKitchen),
        );
      });
      // Crash here leaves a durable unknown attempt. Never infer no output.
      await (trustedKitchen ? _sellingActor(db, actorId) : _actor(db, actorId));
      if (trustedKitchen ||
          (await db.query(
            kitchenLinks,
            where: 'job_id=?',
            whereArgs: [jobId],
          )).isNotEmpty) {
        await _trustedKitchenJob(db, jobId);
      }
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
          if (r['enabled'] == 1)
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
