import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Nonsecret routing identity. This is provenance, never deployment authority,
/// Accounts authentication, provider settlement or an offline entitlement.
class CloudBackendTarget {
  CloudBackendTarget({
    required this.project,
    required this.database,
    required this.namespace,
    required this.publicOrigin,
    required this.accountsOrigin,
    required this.accountsAudience,
  }) {
    if (!RegExp(r'^[a-z][a-z0-9-]{4,62}$').hasMatch(project) ||
        !(database == '(default)' ||
            RegExp(r'^[A-Za-z0-9_-]{1,63}$').hasMatch(database)) ||
        !RegExp(
          r'^cloud_tenant_sets/[A-Za-z0-9_-]{1,80}$',
        ).hasMatch(namespace) ||
        ![publicOrigin, accountsOrigin, accountsAudience].every(validOrigin)) {
      throw const FormatException('Invalid Cloud backend target');
    }
  }
  final String project, database, namespace;
  final String publicOrigin, accountsOrigin, accountsAudience;
  static const protocol = 'cave-cloud-commercial-v1';
  static bool validOrigin(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.path.isEmpty &&
        uri.origin == value;
  }

  /// Exact UTF-8 compact JSON, keys sorted lexicographically, schema numeric 1.
  /// Deliberately excludes source/build revision so safe upgrades retain intent.
  Map<String, Object> toJson() => Map.unmodifiable({
    'accountsAudience': accountsAudience,
    'accountsOrigin': accountsOrigin,
    'database': database,
    'namespace': namespace,
    'project': project,
    'protocol': protocol,
    'publicOrigin': publicOrigin,
    'schema': 1,
  });
  String get binding =>
      sha256.convert(utf8.encode(jsonEncode(toJson()))).toString();
  factory CloudBackendTarget.parse(Object? value) {
    if (value is! Map ||
        (value.keys.cast<String>().toList()..sort()).join(',') !=
            'accountsAudience,accountsOrigin,database,namespace,project,protocol,publicOrigin,schema' ||
        value['schema'] is! int ||
        value['schema'] != 1 ||
        value['protocol'] != protocol ||
        value.entries.any((e) => e.key != 'schema' && e.value is! String)) {
      throw const FormatException('Invalid Cloud backend target');
    }
    return CloudBackendTarget(
      project: value['project'] as String,
      database: value['database'] as String,
      namespace: value['namespace'] as String,
      publicOrigin: value['publicOrigin'] as String,
      accountsOrigin: value['accountsOrigin'] as String,
      accountsAudience: value['accountsAudience'] as String,
    );
  }
}

enum CloudNativeMode { disabled, development, qualifiedRelease }

/// Closed source composition. A digest identifies reviewed evidence; merely
/// constructing this value does not establish approval or activate a backend.
class CloudNativeProfile {
  const CloudNativeProfile.disabled()
    : mode = CloudNativeMode.disabled,
      target = null,
      qualificationSha256 = null;
  const CloudNativeProfile.development()
    : mode = CloudNativeMode.development,
      target = null,
      qualificationSha256 = null;
  CloudNativeProfile.qualifiedRelease({
    required CloudBackendTarget target,
    required String qualificationSha256,
    required String targetBinding,
  }) : mode = CloudNativeMode.qualifiedRelease,
       target = target,
       qualificationSha256 = qualificationSha256 {
    if (!validDigest(qualificationSha256) || targetBinding != target.binding) {
      throw const FormatException('Invalid qualified Cloud profile');
    }
  }
  static const compiledMode = String.fromEnvironment(
    'CAVE_NATIVE_CLOUD_MODE',
    defaultValue: 'disabled',
  );
  static const compiledJson = String.fromEnvironment(
    'CAVE_NATIVE_CLOUD_PROFILE',
  );
  static CloudNativeProfile get compiled =>
      CloudNativeProfile.configuration(compiledMode, compiledJson);
  final CloudNativeMode mode;
  final CloudBackendTarget? target;
  final String? qualificationSha256;
  String? get targetBinding => target?.binding;
  static bool validDigest(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

  factory CloudNativeProfile.configuration(String mode, String encoded) {
    if (mode == 'disabled' && encoded.isEmpty) {
      return const CloudNativeProfile.disabled();
    }
    if (mode == 'development' && encoded.isEmpty) {
      return const CloudNativeProfile.development();
    }
    if (mode != 'qualified-release' ||
        encoded.isEmpty ||
        utf8.encode(encoded).length > 8192) {
      throw const FormatException('Invalid Cloud profile mode');
    }
    final value = jsonDecode(encoded);
    if (value is! Map ||
        (value.keys.cast<String>().toList()..sort()).join(',') !=
            'mode,qualificationSha256,schema,target,targetBinding' ||
        value['schema'] is! int ||
        value['schema'] != 1 ||
        value['mode'] != 'qualified-release' ||
        value['qualificationSha256'] is! String ||
        value['targetBinding'] is! String) {
      throw const FormatException('Invalid qualified Cloud profile');
    }
    return CloudNativeProfile.qualifiedRelease(
      target: CloudBackendTarget.parse(value['target']),
      qualificationSha256: value['qualificationSha256'] as String,
      targetBinding: value['targetBinding'] as String,
    );
  }
}
