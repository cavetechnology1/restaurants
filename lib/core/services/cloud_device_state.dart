import 'cloud_typed_entitlement.dart';

/// Trusted platform receipt, not a portable JSON backup or possession proof.
class CloudDeviceStateReceipt {
  const CloudDeviceStateReceipt({
    required this.incarnation,
    required this.state,
  });
  final String incarnation;
  final CloudLicenseState state;
}

/// Must atomically persist in authenticated, non-rollback platform custody.
/// Provisioning/reset/reinstall recovery is separate; this API cannot create it.
/// Missing custody or stale device incarnation must return null, never a fresh
/// record. A CAS receipt means durability is complete, not merely queued.
abstract interface class CloudDeviceStateBackend {
  Future<CloudDeviceStateReceipt?> read(String incarnation, String scope);
  Future<CloudDeviceStateReceipt?> compareAndSwap(
    String incarnation,
    String scope,
    CloudLicenseState expected,
    CloudLicenseState next,
  );
}

/// Source-only adapter. No OS backend, automatic provisioning or default mount.
/// A caller cannot substitute ordinary files for the backend's trust contract.
class DeviceScopedCloudLicenseStateStore implements CloudLicenseStateStore {
  DeviceScopedCloudLicenseStateStore({
    required this.scope,
    required this.incarnation,
    required this.isCurrent,
    this.backend,
  }) {
    if (scope.isEmpty ||
        scope.length > 1024 ||
        !RegExp(r'^[A-Za-z0-9_-]{16,100}$').hasMatch(incarnation)) {
      throw ArgumentError('Invalid trusted device state binding');
    }
  }
  final String scope, incarnation;
  final bool Function() isCurrent;
  final CloudDeviceStateBackend? backend;
  bool _busy = false;
  CloudLicenseState? _floor;
  static bool _int(int value) => value >= 0 && value <= 9007199254740991;
  bool _valid(CloudLicenseState s) =>
      s.scope == scope &&
      _int(s.version) &&
      _int(s.lastSeenAt) &&
      ((s.highestRevision == null && s.payloadDigest == null) ||
          (s.highestRevision != null &&
              _int(s.highestRevision!) &&
              s.payloadDigest != null &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(s.payloadDigest!)));
  bool _same(CloudLicenseState a, CloudLicenseState b) =>
      a.scope == b.scope &&
      a.version == b.version &&
      a.lastSeenAt == b.lastSeenAt &&
      a.revoked == b.revoked &&
      a.highestRevision == b.highestRevision &&
      a.payloadDigest == b.payloadDigest;
  bool _advances(CloudLicenseState old, CloudLicenseState next) =>
      _valid(next) &&
      next.version >= old.version &&
      next.lastSeenAt >= old.lastSeenAt &&
      (!old.revoked || next.revoked) &&
      (old.highestRevision == null ||
          (next.highestRevision != null &&
              next.highestRevision! >= old.highestRevision! &&
              (next.highestRevision != old.highestRevision ||
                  next.payloadDigest == old.payloadDigest))) &&
      (next.version != old.version || _same(old, next));
  CloudLicenseState? _accept(CloudDeviceStateReceipt? receipt) {
    if (receipt == null ||
        receipt.incarnation != incarnation ||
        !_valid(receipt.state) ||
        (_floor != null && !_advances(_floor!, receipt.state))) {
      return null;
    }
    _floor = receipt.state;
    return receipt.state;
  }

  @override
  Future<CloudLicenseState?> load(String requestedScope) async {
    if (_busy || backend == null || requestedScope != scope) return null;
    _busy = true;
    try {
      if (!isCurrent()) return null;
      final accepted = _accept(await backend!.read(incarnation, scope));
      return isCurrent() ? accepted : null;
    } catch (_) {
      return null;
    } finally {
      _busy = false;
    }
  }

  @override
  Future<bool> compareAndSwap(
    String requestedScope,
    CloudLicenseState expected,
    CloudLicenseState next,
  ) async {
    if (_busy ||
        backend == null ||
        requestedScope != scope ||
        !_valid(expected) ||
        !_advances(expected, next) ||
        expected.version >= 9007199254740991 ||
        next.version != expected.version + 1 ||
        (_floor != null && !_same(_floor!, expected))) {
      return false;
    }
    _busy = true;
    try {
      if (!isCurrent()) return false;
      final accepted = _accept(
        await backend!.compareAndSwap(incarnation, scope, expected, next),
      );
      return isCurrent() && accepted != null && _same(accepted, next);
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }
}
