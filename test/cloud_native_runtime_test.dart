import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
// ignore: avoid_relative_lib_imports
import '../lib/core/services/cloud_native_runtime.dart';

class Client extends http.BaseClient {
  int requests = 0, closes = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    throw StateError('No HTTP expected');
  }

  @override
  void close() {
    closes++;
  }
}

void main() {
  test(
    'native route is default-off and cannot activate on release/web/mobile',
    () {
      expect(CloudNativeSetupPolicy.requested, false);
      expect(
        CloudNativeSetupPolicy.allowed(
          requested: false,
          release: false,
          web: false,
          desktop: true,
        ),
        false,
      );
      expect(
        CloudNativeSetupPolicy.allowed(
          requested: true,
          release: true,
          web: false,
          desktop: true,
        ),
        false,
      );
      expect(
        CloudNativeSetupPolicy.allowed(
          requested: true,
          release: false,
          web: true,
          desktop: true,
        ),
        false,
      );
      expect(
        CloudNativeSetupPolicy.allowed(
          requested: true,
          release: false,
          web: false,
          desktop: false,
        ),
        false,
      );
      expect(
        CloudNativeSetupPolicy.allowed(
          requested: true,
          release: false,
          web: false,
          desktop: true,
        ),
        true,
      );
    },
  );
  for (final product in ['pos', 'restaurants']) {
    test(
      '$product composition does not touch disk/browser/network on startup or disposal',
      () async {
        final client = Client();
        var directories = 0, browsers = 0;
        final runtime = CloudNativeRuntime(
          product: product,
          httpClient: client,
          supportDirectory: () async {
            directories++;
            throw StateError('No directory expected');
          },
          openBrowser: (uri) async {
            browsers++;
            return false;
          },
        );
        expect(runtime.access.offlineAvailable, true);
        expect(runtime.access.connected, false);
        final checkout = Uri.parse(
          'https://pay.whish.money/checkout/synthetic',
        );
        expect(await runtime.openCheckout(checkout), false);
        for (final url in [
          'https://whish.money/checkout/fictional',
          'https://fictional-collect.whish.money/checkout/fictional',
          'https://whish.money.evil.invalid/checkout/fictional',
          'https://whish.money:8443/checkout/fictional',
        ]) {
          expect(await runtime.openCheckout(Uri.parse(url)), false);
        }
        expect(
          browsers,
          0,
          reason: 'A valid provider URL cannot open without a current session',
        );
        expect(directories, 0);
        expect(browsers, 0);
        expect(client.requests, 0);
        runtime.dispose();
        runtime.dispose();
        expect(client.closes, 1);
        expect(await runtime.openCheckout(checkout), false);
        expect(
          browsers,
          0,
          reason: 'Disposal cannot retain checkout authority',
        );
        expect(directories, 0);
        expect(client.requests, 0);
      },
    );
    test(
      '$product explicit intent uses product-private files and stable restart IDs',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'fake-native-runtime-',
        );
        try {
          final first = CloudNativeRuntime(
            product: product,
            httpClient: Client(),
            supportDirectory: () async => directory,
          );
          final intent = await first.access.prepareIntent('fictional');
          first.dispose();
          final next = CloudNativeRuntime(
            product: product,
            httpClient: Client(),
            supportDirectory: () async => directory,
          );
          final reused = await next.access.prepareIntent('fictional');
          expect(reused.key, intent.key);
          expect(reused.binding.toQuery(), intent.binding.toQuery());
          final organization = await next.access.prepareOrganizationIntent!(
            'Fictional company',
          );
          expect(organization.organization, isNot(intent.binding.instance));
          expect(
            await File(
              '${directory.path}/cave-cloud-native/$product/installation.json',
            ).exists(),
            true,
          );
          expect(
            await File(
              '${directory.path}/cave-cloud-native/$product/organization-create.json',
            ).exists(),
            true,
          );
          next.dispose();
        } finally {
          await directory.delete(recursive: true);
        }
      },
    );
  }
  test('unsupported product rejected before client use', () {
    final client = Client();
    expect(
      () => CloudNativeRuntime(product: 'other', httpClient: client),
      throwsArgumentError,
    );
    expect(client.requests, 0);
  });
}
