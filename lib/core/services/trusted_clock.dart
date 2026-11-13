import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:cave_restaurants/core/database/app_database.dart';
import 'package:cave_restaurants/core/services/api_route.dart';
import 'package:cave_restaurants/core/services/preferences_service.dart';

/// What we know about the computer's clock right now.
class ClockHealth {
  const ClockHealth({
    required this.effectiveNow,
    required this.rollbackDetected,
    required this.tampered,
    required this.rollbackRuntime,
    this.serverSkew,
  });

  /// The time subscription checks should use: never earlier than the latest
  /// time this install has already seen, even if the OS clock was set back.
  final DateTime effectiveNow;

  /// The OS clock is behind evidence of a later time (or the stored
  /// evidence was edited). Needs one online check to clear.
  final bool rollbackDetected;
  final bool tampered;

  /// App runtime spent in the rollback state so far.
  final Duration rollbackRuntime;

  /// server time minus local time at the last online check, if any.
  final Duration? serverSkew;

  bool get verifyRequired =>
      rollbackDetected && rollbackRuntime >= TrustedClock.rollbackRuntimeLimit;

  Duration get runtimeLeft {
    final left = TrustedClock.rollbackRuntimeLimit - rollbackRuntime;
    return left.isNegative ? Duration.zero : left;
  }

  factory ClockHealth.ok(DateTime now) => ClockHealth(
    effectiveNow: now,
    rollbackDetected: false,
    tampered: false,
    rollbackRuntime: Duration.zero,
  );
}

/// A clock the subscription check can lean on without needing internet.
///
/// The OS date alone can't be trusted - an owner can simply set it back to
/// stretch a subscription. So this keeps a tamper-evident "latest time ever
/// seen" (a high-water mark) plus the newest order timestamp as independent
/// evidence, and:
///  - never lets effective time go backwards;
///  - flags a rollback once the OS clock is more than [rollbackTolerance]
///    behind that evidence;
///  - counts app runtime spent in that state, and after
///    [rollbackRuntimeLimit] asks for a single online check (any HTTPS
///    response carries the server's date) - which also fixes honest cases
///    like a dead clock battery, without ever locking selling.
///
/// Stored values are HMAC-signed with a key tied to this install, so editing
/// the database by hand is detected. A determined person who patches the
/// program itself can still get around any fully offline check - this stops
/// the casual "change the Windows date" trick.
class TrustedClock {
  TrustedClock({
    DateTime Function()? clock,
    PreferencesService? prefs,
    Future<DateTime?> Function()? latestEvidence,
  }) : _clock = clock ?? DateTime.now,
       _prefs = prefs,
       _latestEvidence = latestEvidence;

  static final TrustedClock _defaultInstance = TrustedClock();
  @visibleForTesting
  static TrustedClock? instanceOverride;
  static TrustedClock get instance => instanceOverride ?? _defaultInstance;

  static const rollbackTolerance = Duration(hours: 24);
  static const rollbackRuntimeLimit = Duration(hours: 72);
  static const skewTolerance = Duration(minutes: 10);
  static const _hwmWriteEvery = Duration(seconds: 30);
  static const _maxTickCredit = Duration(minutes: 2);

  static const _secret = 'cave-restaurants/clock/v1/7f3c9a1e5d2b8046';
  static const _kInstallId = 'tc_install_id';
  static const _kHwm = 'tc_hwm';
  static const _kRuntime = 'tc_rollback_runtime_s';
  static const _kTampered = 'tc_tampered';
  static const _kRejectedEvidence = 'tc_rejected_evidence';

  final DateTime Function() _clock;
  PreferencesService? _prefs;
  final Future<DateTime?> Function()? _latestEvidence;

  PreferencesService get _p => _prefs ??= PreferencesService();

  ClockHealth? _last;
  final _healthChanges = StreamController<ClockHealth>.broadcast();
  Stream<ClockHealth> get healthChanges => _healthChanges.stream;
  final verifying = ValueNotifier(false);
  Future<bool>? _onlineCheck;
  Duration? _serverSkew;
  Timer? _ticker;
  // Monotonic: unaffected by anyone changing the OS date mid-session.
  final Stopwatch _uptime = Stopwatch();
  Duration _lastTickAt = Duration.zero;
  Future<void> _operations = Future.value();

  // A signed value and its signature are separate SQLite writes. License
  // checks, the timer and online verification must never read halfway
  // through another observation's writes.
  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _operations.then((_) => action());
    _operations = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return next;
  }

  /// The most recent observation, synchronously - for UI that can't await.
  ClockHealth get lastHealth => _last ?? ClockHealth.ok(_clock().toUtc());

  /// A random per-install identifier - not a secret (safe to show on
  /// screen and read out over the phone), but stable for this install's
  /// lifetime. Used both as an ingredient of the tamper-evidence HMAC key
  /// below and, separately, as the audience of a support-issued unlock
  /// token (see RecoveryKeyService.resetOwnerPasswordWithSupportToken) so
  /// a token minted for one shop's device can't be replayed on another.
  Future<String> installId() async {
    var id = await _p.getString(_kInstallId);
    if (id == null || id.isEmpty) {
      final r = Random.secure();
      id =
          List.generate(
            16,
            (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
      await _p.setString(_kInstallId, id);
    }
    return id;
  }

  Future<String> _key() async => '$_secret/${await installId()}';

  Future<String> _sign(String name, String value) async {
    final mac = Hmac(sha256, utf8.encode(await _key()));
    return mac.convert(utf8.encode('$name|$value')).toString();
  }

  Future<void> _writeSigned(String name, String value) async {
    await _p.setString(name, value);
    await _p.setString('${name}_sig', await _sign(name, value));
  }

  /// (value, bad): bad = a value is present but its signature doesn't match.
  Future<({String? value, bool bad})> _readSigned(String name) async {
    final value = await _p.getString(name);
    if (value == null) return (value: null, bad: false);
    final sig = await _p.getString('${name}_sig');
    if (sig == null || sig != await _sign(name, value)) {
      return (value: null, bad: true);
    }
    return (value: value, bad: false);
  }

  /// SQLite's datetime('now') is UTC without a zone marker.
  static DateTime? parseDbTime(String? s) {
    if (s == null || s.isEmpty) return null;
    final hasZone = s.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(s);
    final normalized = s.contains('T') ? s : s.replaceFirst(' ', 'T');
    return DateTime.tryParse(hasZone ? normalized : '${normalized}Z')?.toUtc();
  }

  Future<DateTime?> _defaultEvidence() async {
    final rows = await AppDatabase.instance.db.rawQuery(
      'SELECT MAX(created_at) AS t FROM orders',
    );
    return parseDbTime(rows.first['t'] as String?);
  }

  /// Reads (and, when safe, advances) the clock state. [elapsed] is app
  /// runtime since the last call; it only counts toward the rollback limit.
  Future<ClockHealth> observe({Duration elapsed = Duration.zero}) =>
      _serial(() => _observe(elapsed: elapsed));

  Future<ClockHealth> _observe({Duration elapsed = Duration.zero}) async {
    final now = _clock().toUtc();

    var tampered = false;
    final flag = await _readSigned(_kTampered);
    if (flag.bad || flag.value == '1') tampered = true;

    final hwmRead = await _readSigned(_kHwm);
    if (hwmRead.bad) tampered = true;
    final hwm =
        hwmRead.value == null
            ? null
            : DateTime.tryParse(hwmRead.value!)?.toUtc();

    var orderEvidence = await (_latestEvidence ?? _defaultEvidence)();
    final rejectedRead = await _readSigned(_kRejectedEvidence);
    if (rejectedRead.bad) tampered = true;
    final rejected = DateTime.tryParse(rejectedRead.value ?? '')?.toUtc();
    if (orderEvidence != null &&
        rejected != null &&
        !orderEvidence.isAfter(rejected)) {
      orderEvidence = null;
    }
    DateTime? evidence = hwm;
    if (orderEvidence != null &&
        (evidence == null || orderEvidence.isAfter(evidence))) {
      evidence = orderEvidence;
    }

    final rtRead = await _readSigned(_kRuntime);
    if (rtRead.bad) tampered = true;
    final rollback =
        tampered ||
        (evidence != null && evidence.difference(now) > rollbackTolerance);

    if (tampered && flag.value != '1') await _writeSigned(_kTampered, '1');

    var runtime = Duration(seconds: int.tryParse(rtRead.value ?? '') ?? 0);

    if (rollback) {
      if (elapsed > Duration.zero) {
        runtime += elapsed > _maxTickCredit ? _maxTickCredit : elapsed;
        await _writeSigned(_kRuntime, '${runtime.inSeconds}');
      }
    } else {
      if (runtime > Duration.zero) {
        runtime = Duration.zero;
        await _writeSigned(_kRuntime, '0');
      }
      if (hwm == null || now.isAfter(hwm.add(_hwmWriteEvery))) {
        await _writeSigned(_kHwm, now.toIso8601String());
      }
    }

    final effective =
        evidence != null && evidence.isAfter(now) ? evidence : now;
    final health = ClockHealth(
      effectiveNow: effective,
      rollbackDetected: rollback,
      tampered: tampered,
      rollbackRuntime: runtime,
      serverSkew: _serverSkew,
    );
    final previous = _last;
    _last = health;
    if (previous == null ||
        previous.rollbackDetected != health.rollbackDetected ||
        previous.tampered != health.tampered ||
        previous.rollbackRuntime.inMinutes !=
            health.rollbackRuntime.inMinutes ||
        previous.serverSkew != health.serverSkew) {
      _healthChanges.add(health);
    }
    return health;
  }

  /// An online check succeeded: the server's date is the truth. Resets the
  /// high-water mark to it (clearing false alarms such as a clock that was
  /// briefly set far ahead) and the tamper/runtime state.
  Future<ClockHealth> applyServerTime(DateTime serverUtc) =>
      _serial(() => _applyServerTime(serverUtc));

  Future<ClockHealth> _applyServerTime(DateTime serverUtc) async {
    final now = _clock().toUtc();
    _serverSkew = serverUtc.toUtc().difference(now);
    await _writeSigned(_kHwm, serverUtc.toUtc().toIso8601String());
    await _writeSigned(_kTampered, '0');
    await _writeSigned(_kRuntime, '0');
    // An order imported with a future date must not undo a successful
    // server verification on the very next observation.
    final evidence = await (_latestEvidence ?? _defaultEvidence)();
    if (evidence != null &&
        evidence.difference(serverUtc) > rollbackTolerance) {
      await _writeSigned(
        _kRejectedEvidence,
        evidence.toUtc().toIso8601String(),
      );
    }
    return _observe();
  }

  static DateTime? parseHttpDate(String? header) {
    if (header == null) return null;
    try {
      return HttpDate.parse(header).toUtc();
    } catch (_) {
      return null;
    }
  }

  /// Any HTTPS response carries the server's `Date` header, and TLS makes it
  /// authentic - so a HEAD request is enough. Fails quietly when offline.
  Future<bool> verifyOnline({http.Client? client}) {
    final active = _onlineCheck;
    if (active != null) return active;
    verifying.value = true;
    final future = _verifyOnline(client: client).whenComplete(() {
      _onlineCheck = null;
      verifying.value = false;
    });
    _onlineCheck = future;
    return future;
  }

  Future<bool> _verifyOnline({http.Client? client}) async {
    final c = client ?? http.Client();
    try {
      final res = await c
          .head(ApiRoute.route(Uri.https('disabled.invalid', '/')))
          .timeout(const Duration(seconds: 8));
      final serverTime = parseHttpDate(res.headers['date']);
      if (serverTime == null) return false;
      await applyServerTime(serverTime);
      return true;
    } catch (e) {
      debugPrint('[TrustedClock] verifyOnline: $e');
      return false;
    } finally {
      if (client == null) c.close();
    }
  }

  /// Observe now and then every minute while the app runs.
  void start() {
    if (_ticker != null) return;
    _uptime.start();
    _lastTickAt = Duration.zero;
    unawaited(verifyAtStartup());
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) {
      final at = _uptime.elapsed;
      final elapsed = at - _lastTickAt;
      _lastTickAt = at;
      unawaited(observe(elapsed: elapsed));
    });
  }

  /// Check a saved warning as soon as the app opens. The UI can show
  /// "checking" while online verification runs, without delaying selling.
  Future<void> verifyAtStartup({http.Client? client}) async {
    verifying.value = true;
    try {
      final health = await observe();
      if (health.rollbackDetected) await verifyOnline(client: client);
    } catch (e) {
      debugPrint('[TrustedClock] startup verification: $e');
    } finally {
      verifying.value = false;
    }
  }

  void stop() {
    _ticker?.cancel();
    _ticker = null;
  }
}
