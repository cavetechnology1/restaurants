// Synthetic manifests only. The counting MockClient intercepts the real
// package:http path, rather than relying on Flutter's default HTTP 400 stub.
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:cave_restaurants/core/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _fakeManifest = 'https://updates.synthetic.invalid/manifest.json';

Future<({UpdateCheckResult result, List<http.Request> requests})> _checkFake(
  String body, {
  String? manifestUrl,
  int statusCode = 200,
  bool offline = false,
}) async {
  final requests = <http.Request>[];
  final result = await http.runWithClient(
    () =>
        manifestUrl == null
            ? UpdateService().checkForUpdates()
            : UpdateService().checkForUpdates(manifestUrl: manifestUrl),
    () => MockClient((request) async {
      requests.add(request);
      if (offline) {
        throw http.ClientException('Synthetic offline.', request.url);
      }
      return http.Response(body, statusCode);
    }),
  );
  return (result: result, requests: requests);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'Synthetic Restaurants',
      packageName: 'invalid.synthetic.restaurants',
      version: '1.2.1',
      buildNumber: '5',
      buildSignature: '',
    );
  });

  test(
    'unconfigured default returns unavailable without an HTTP request',
    () async {
      expect(UpdateService().isConfigured, isFalse);
      final check = await _checkFake('{"version":"9.0.0"}');

      expect(check.requests, isEmpty);
      expect(check.result.status.name, 'unavailable');
      expect(check.result.hasUpdate, isFalse);
      expect(check.result.currentVersion, '1.2.1');
      expect(check.result.latestVersion, isNull);
      expect(check.result.downloadUrl, isNull);
      expect(check.result.errorMessage, isNull);
    },
  );

  for (final url in [
    '',
    '   ',
    UpdateService.defaultManifestUrl,
    'https://disabled.invalid/manifest.json?synthetic=1',
  ]) {
    test('unconfigured manifest makes zero HTTP requests: "$url"', () async {
      final check = await _checkFake('{"version":"9.0.0"}', manifestUrl: url);

      expect(check.requests, isEmpty);
      expect(check.result.status.name, 'unavailable');
      expect(check.result.hasUpdate, isFalse);
    });
  }

  test(
    'counter canary: configured fake feed reaches the real parser',
    () async {
      final check = await _checkFake(
        '{"version":"1.2.1"}',
        manifestUrl: _fakeManifest,
      );

      expect(check.requests, hasLength(1));
      expect(check.requests.single.url, Uri.parse(_fakeManifest));
      expect(check.requests.single.method, 'GET');
      expect(check.result.status, UpdateCheckStatus.upToDate);
      expect(check.result.currentVersion, '1.2.1');
      expect(check.result.latestVersion, '1.2.1');
    },
  );

  test(
    'configured manifest retains newer-version, notes and platform installer',
    () async {
      final check = await _checkFake(
        jsonEncode({
          'version': '1.2.10',
          'notes': 'Synthetic release notes.',
          'download_url': 'https://downloads.synthetic.invalid/fallback',
          'download_url_${Platform.operatingSystem}':
              'https://downloads.synthetic.invalid/platform',
        }),
        manifestUrl: _fakeManifest,
      );

      expect(check.requests, hasLength(1));
      expect(check.result.status, UpdateCheckStatus.updateAvailable);
      expect(check.result.hasUpdate, isTrue);
      expect(check.result.latestVersion, '1.2.10');
      expect(check.result.releaseNotes, 'Synthetic release notes.');
      expect(
        check.result.downloadUrl,
        'https://downloads.synthetic.invalid/platform',
      );
    },
  );

  test(
    'configured manifest retains installer fallback and required minimum',
    () async {
      final check = await _checkFake(
        jsonEncode({
          'version': '2.0.0',
          'min_supported_version': '1.3.0',
          'download_url': 'https://downloads.synthetic.invalid/fallback',
        }),
        manifestUrl: _fakeManifest,
      );

      expect(check.requests, hasLength(1));
      expect(check.result.status, UpdateCheckStatus.updateRequired);
      expect(check.result.hasUpdate, isTrue);
      expect(
        check.result.downloadUrl,
        'https://downloads.synthetic.invalid/fallback',
      );
    },
  );

  test('configured optional update can omit a download link', () async {
    final check = await _checkFake(
      '{"version":"2.0.0","min_supported_version":"1.2.1"}',
      manifestUrl: _fakeManifest,
    );

    expect(check.requests, hasLength(1));
    expect(check.result.status, UpdateCheckStatus.updateAvailable);
    expect(check.result.downloadUrl, isNull);
  });

  for (final version in ['1.2.0', '1.2.1+99']) {
    test(
      'configured feed comparison retains installed-version handling: $version',
      () async {
        final check = await _checkFake(
          jsonEncode({'version': version}),
          manifestUrl: _fakeManifest,
        );

        expect(check.requests, hasLength(1));
        expect(check.result.status, UpdateCheckStatus.upToDate);
        expect(check.result.hasUpdate, isFalse);
      },
    );
  }

  for (final body in ['{', '[]', '{}', '{"version":" "}']) {
    test(
      'configured malformed manifest is an error, not up to date: $body',
      () async {
        final check = await _checkFake(body, manifestUrl: _fakeManifest);

        expect(check.requests, hasLength(1));
        expect(check.result.status, UpdateCheckStatus.error);
        expect(check.result.hasUpdate, isFalse);
        expect(check.result.errorMessage, isNotEmpty);
      },
    );
  }

  test('configured HTTP failure is an error, not up to date', () async {
    final check = await _checkFake(
      '',
      manifestUrl: _fakeManifest,
      statusCode: 503,
    );

    expect(check.requests, hasLength(1));
    expect(check.result.status, UpdateCheckStatus.error);
    expect(check.result.errorMessage, 'HTTP 503');
  });

  test(
    'configured offline failure is an error, not unavailable or up to date',
    () async {
      final check = await _checkFake(
        '',
        manifestUrl: _fakeManifest,
        offline: true,
      );

      expect(check.requests, hasLength(1));
      expect(check.result.status, UpdateCheckStatus.error);
      expect(check.result.errorMessage, contains('Synthetic offline.'));
    },
  );
}
