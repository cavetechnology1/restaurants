// Every release, identity, signature and installer here is fictional. Keys are
// generated for this test process only; no production feed or custody is used.
import 'dart:convert';
import 'dart:io';
import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

const feed = 'https://release.synthetic.invalid/beta/latest.json';
final now = DateTime.utc(2026, 11, 20, 12);
final installer = utf8.encode('fictional installer bytes');
String encode(List<int> b) => base64Url.encode(b).replaceAll('=', '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SimpleKeyPair key;
  late DesktopUpdateTrust trust;
  setUpAll(() async {
    key = await Ed25519().newKeyPair();
    trust = DesktopUpdateTrust(
      product: 'cave-restaurants',
      channel: 'beta',
      keys: {'fictional-release': (await key.extractPublicKey()).bytes},
    );
  });
  setUp(
    () => PackageInfo.setMockInitialValues(
      appName: 'Fictional test app',
      packageName: 'invalid.synthetic.app',
      version: '1.2.1',
      buildNumber: '5',
      buildSignature: '',
    ),
  );

  Map<String, dynamic> payload() => {
    'schema': 1,
    'product': 'cave-restaurants',
    'channel': 'beta',
    'version': '1.2.1',
    'build': 6,
    'minVersion': '1.0.0',
    'minBuild': 0,
    'publishedAt':
        now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch,
    'expiresAt': now.add(const Duration(days: 1)).millisecondsSinceEpoch,
    'notes': 'Fictional release only.',
    'artifacts': {
      Platform.operatingSystem: {
        'url':
            'https://release.synthetic.invalid/files/fictional-installer.zip',
        'sha256': sha256.convert(installer).toString(),
        'size': installer.length,
      },
    },
  };
  Future<Map<String, dynamic>> signed(Map<String, dynamic> p) async {
    final body = encode(utf8.encode(jsonEncode(p)));
    final signature = await Ed25519().sign(
      utf8.encode('CaveDesktopUpdate/v1\u0000fictional-release\u0000$body'),
      keyPair: key,
    );
    return {
      'algorithm': 'Ed25519',
      'keyId': 'fictional-release',
      'payload': body,
      'signature': encode(signature.bytes),
    };
  }

  Future<
    ({
      UpdateCheckResult result,
      List<http.BaseRequest> requests,
      UpdateService service,
    })
  >
  check(
    Object? body, {
    DesktopUpdateTrust? authority,
    int status = 200,
    bool offline = false,
    String url = feed,
    String? rawBody,
  }) async {
    final requests = <http.BaseRequest>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (offline) throw http.ClientException('Fictional network unavailable');
      return http.Response(rawBody ?? jsonEncode(body), status);
    });
    addTearDown(client.close);
    final service = UpdateService(
      trust: authority ?? trust,
      now: () => now,
      client: client,
    );
    final result = await service.checkForUpdates(manifestUrl: url);
    return (result: result, requests: requests, service: service);
  }

  test('unconfigured builds report unavailable without network', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('{}', 200);
    });
    addTearDown(client.close);
    final service = UpdateService(client: client);
    expect(service.isConfigured, false);
    final result = await service.checkForUpdates();
    expect(result.status, UpdateCheckStatus.unavailable);
    expect(result.currentVersion, '1.2.1+5');
    expect(result.hasUpdate, false);
    expect(requests, 0);
  });

  test('signed same-version higher build offers exact artifact', () async {
    final c = await check(await signed(payload()));
    expect(c.requests, hasLength(1));
    expect(c.requests.single.followRedirects, false);
    expect(c.result.status, UpdateCheckStatus.updateAvailable);
    expect(c.result.latestVersion, '1.2.1+6');
    expect(c.result.channel, 'beta');
    expect(c.result.artifactSha256, sha256.convert(installer).toString());
    expect(c.result.artifactSize, installer.length);
    expect(c.result.releaseNotes, 'Fictional release only.');
  });

  test(
    'minimum supported exact build requires update without an execution API',
    () async {
      final p =
          payload()
            ..['minVersion'] = '1.2.1'
            ..['minBuild'] = 6;
      final c = await check(await signed(p));
      expect(c.result.status, UpdateCheckStatus.updateRequired);
      expect(
        c.result.downloadUrl,
        startsWith('https://release.synthetic.invalid/'),
      );
    },
  );

  for (final build in [4, 5]) {
    test(
      'older/equal releases never offer downgrade or installer: $build',
      () async {
        final c = await check(await signed(payload()..['build'] = build));
        expect(c.result.status, UpdateCheckStatus.upToDate);
        expect(c.result.downloadUrl, null);
        expect(c.result.artifactSha256, null);
      },
    );
  }

  final mutations = <String, void Function(Map<String, dynamic>)>{
    'foreign product': (p) => p['product'] = 'cave-foreign',
    'foreign channel': (p) => p['channel'] = 'stable',
    'unknown schema': (p) => p['schema'] = 2,
    'floating schema': (p) => p['schema'] = 1.0,
    'malformed version': (p) => p['version'] = 'version-2.0.0',
    'build conflict': (p) => p['version'] = '1.2.1+99',
    'future publication':
        (p) =>
            p['publishedAt'] =
                now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
    'expired publication': (p) => p['expiresAt'] = now.millisecondsSinceEpoch,
    'unbounded lifetime':
        (p) =>
            p['expiresAt'] =
                now.add(const Duration(days: 40)).millisecondsSinceEpoch,
    'minimum above release': (p) => p['minVersion'] = '9.0.0',
    'unknown payload field': (p) => p['unexpected'] = true,
    'foreign artifact origin':
        (p) =>
            (p['artifacts'] as Map).values.first['url'] =
                'https://evil.synthetic.invalid/installer',
    'HTTP artifact':
        (p) =>
            (p['artifacts'] as Map).values.first['url'] =
                'http://release.synthetic.invalid/installer',
    'artifact credentials':
        (p) =>
            (p['artifacts'] as Map).values.first['url'] =
                'https://user:pass@release.synthetic.invalid/installer',
    'artifact query':
        (p) =>
            (p['artifacts'] as Map).values.first['url'] =
                'https://release.synthetic.invalid/installer?next=foreign',
    'invalid hash':
        (p) => (p['artifacts'] as Map).values.first['sha256'] = 'missing',
    'empty artifact': (p) => (p['artifacts'] as Map).values.first['size'] = 0,
    'unknown platform':
        (p) =>
            (p['artifacts'] as Map)['phone'] =
                (p['artifacts'] as Map).values.first,
  };
  for (final entry in mutations.entries) {
    test('signed invalid release rejected: ${entry.key}', () async {
      final p = payload();
      entry.value(p);
      final c = await check(await signed(p));
      expect(c.result.status, UpdateCheckStatus.error);
      expect(c.result.hasUpdate, false);
      expect(c.result.downloadUrl, null);
    });
  }

  test(
    'stable channel rejects prerelease even when signed by its trusted key',
    () async {
      final stable = DesktopUpdateTrust(
        product: 'cave-restaurants',
        channel: 'stable',
        keys: trust.keys,
      );
      final p =
          payload()
            ..['channel'] = 'stable'
            ..['version'] = '2.0.0-beta.1';
      expect(
        (await check(await signed(p), authority: stable)).result.status,
        UpdateCheckStatus.error,
      );
    },
  );

  test(
    'missing current-platform artifact is unavailable, not current',
    () async {
      final other = Platform.operatingSystem == 'windows' ? 'macos' : 'windows';
      final p = payload();
      p['artifacts'] = {other: (p['artifacts'] as Map).values.first};
      expect(
        (await check(await signed(p))).result.status,
        UpdateCheckStatus.unavailable,
      );
    },
  );

  for (final kind in [
    'unsigned legacy',
    'bad signature',
    'unknown key',
    'algorithm',
    'extra field',
  ]) {
    test('untrusted envelope refused: $kind', () async {
      final e = await signed(payload());
      if (kind == 'unsigned legacy') {
        e
          ..clear()
          ..addAll({
            'version': '99.0.0',
            'download_url': 'https://evil.invalid/file',
          });
      }
      if (kind == 'bad signature') e['signature'] = encode(List.filled(64, 0));
      if (kind == 'unknown key') e['keyId'] = 'foreign';
      if (kind == 'algorithm') e['algorithm'] = 'none';
      if (kind == 'extra field') e['extra'] = true;
      final c = await check(e);
      expect(c.result.status, UpdateCheckStatus.error);
      expect(c.result.hasUpdate, false);
    });
  }

  for (final status in [302, 404, 503]) {
    test('HTTP $status does not grant update authority', () async {
      expect(
        (await check(await signed(payload()), status: status)).result.status,
        UpdateCheckStatus.error,
      );
    });
  }
  test('offline, malformed and oversized bodies remain non-updates', () async {
    for (final raw in ['{', '[]', 'x' * 200001]) {
      expect(
        (await check(null, rawBody: raw)).result.status,
        UpdateCheckStatus.error,
      );
    }
    expect(
      (await check(null, offline: true)).result.status,
      UpdateCheckStatus.error,
    );
  });
  for (final url in [
    'http://release.synthetic.invalid/feed',
    'https://user:pass@release.synthetic.invalid/feed',
  ]) {
    test('unsafe manifest URL refused before HTTP: $url', () async {
      final c = await check(null, url: url);
      expect(c.requests, isEmpty);
      expect(c.result.status, UpdateCheckStatus.error);
    });
  }

  test(
    'installer checksum verifies actual selected bytes and rejects tampering and links',
    () async {
      final c = await check(await signed(payload()));
      final dir = await Directory.systemTemp.createTemp(
        'fictional-update-installer-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/installer.zip');
      await file.writeAsBytes(installer);
      expect(await c.service.verifyInstallerFile(file.path, c.result), true);
      final link = Link('${dir.path}/alias');
      await link.create(file.path);
      expect(await c.service.verifyInstallerFile(link.path, c.result), false);
      await file.writeAsBytes(List.filled(installer.length, 0));
      expect(await c.service.verifyInstallerFile(file.path, c.result), false);
      await file.writeAsBytes([0]);
      expect(await c.service.verifyInstallerFile(file.path, c.result), false);
      expect(
        await c.service.verifyInstallerFile('${dir.path}/missing', c.result),
        false,
      );
    },
  );
}
