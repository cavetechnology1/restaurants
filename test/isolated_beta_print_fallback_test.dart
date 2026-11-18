import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'package:cave_restaurants/core/services/print_service.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _EagerPaths extends PathProviderPlatform {
  _EagerPaths(this.path);
  final String path;
  int calls = 0;
  @override
  Future<String?> getApplicationSupportPath() async {
    calls++;
    await Directory(path).create(recursive: true);
    return path;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'pre-bootstrap receipt writer cannot invoke an eager beta support provider',
    () async {
      IsolatedBetaRuntime.resetForTesting();
      final oldPaths = PathProviderPlatform.instance;
      final raw = await Directory.systemTemp.createTemp('owned-early-receipt-');
      final base = Directory(await raw.resolveSymbolicLinks());
      final provider = _EagerPaths(
        '${base.path}/Library/Application Support/${IsolatedBetaRuntime.appId}',
      );
      try {
        final positive = _EagerPaths('${base.path}/effective-provider-canary');
        expect(await positive.getApplicationSupportPath(), positive.path);
        expect(positive.calls, 1);
        expect(await Directory(positive.path).exists(), isTrue);
        await Directory(positive.path).delete();
        PathProviderPlatform.instance = provider;
        var rasters = 0;
        final result = await PrintService().saveReceiptFallbackFiles(
          Uint8List.fromList([37, 80, 68, 70]),
          'early',
          timestamp: () => 7,
          rasterize: (bytes) async {
            rasters++;
            return Uint8List.fromList([137, 80, 78, 71]);
          },
        );
        if (IsolatedBetaRuntime.enabled) {
          expect(result.pdfPath, isNull);
          expect(result.imagePath, isNull);
          expect(provider.calls, 0);
          expect(rasters, 0);
          expect(await Directory(provider.path).exists(), isFalse);
        } else {
          expect(provider.calls, 1);
          expect(rasters, 1);
          expect(
            result.pdfPath,
            '${provider.path}/receipts/receipt_early_7.pdf',
          );
          expect(
            result.imagePath,
            '${provider.path}/receipts/receipt_early_7.png',
          );
        }
      } finally {
        IsolatedBetaRuntime.resetForTesting();
        PathProviderPlatform.instance = oldPaths;
        await base.delete(recursive: true);
      }
    },
  );
  for (final entry in ['allowed', 'directory', 'pdf', 'png']) {
    test(
      'receipt fallback $entry uses guarded production writer without printer',
      () async {
        IsolatedBetaRuntime.resetForTesting();
        final oldPaths = PathProviderPlatform.instance;
        final oldHttp = HttpOverrides.current;
        final raw = await Directory.systemTemp.createTemp(
          'owned-print-fallback-',
        );
        final base = Directory(await raw.resolveSymbolicLinks());
        final root =
            '${base.path}/Library/Application Support/${IsolatedBetaRuntime.appId}';
        await Directory(root).create(recursive: true);
        final provider = _Paths(root);
        PathProviderPlatform.instance = provider;
        try {
          await IsolatedBetaRuntime.prepare(
            identityProbe:
                () async => {
                  'appId': IsolatedBetaRuntime.appId,
                  'appName': IsolatedBetaRuntime.appName,
                  'appVersion': '1.0.0',
                  'appBuild': '1',
                },
            supportCandidateProbe: () async => root,
            isMacOS: true,
          );
          final outside = Directory('${base.path}/sentinels');
          await outside.create();
          final sentinel = File('${outside.path}/unchanged');
          await sentinel.writeAsString('preserve');
          final receipts = Directory('$root/receipts');
          final pdf = '$root/receipts/receipt_owned_123.pdf';
          final png = '$root/receipts/receipt_owned_123.png';
          if (entry == 'directory') {
            await Link(receipts.path).create(outside.path);
          } else {
            await receipts.create();
            if (entry == 'pdf' || entry == 'png') {
              await Link(entry == 'pdf' ? pdf : png).create(sentinel.path);
            }
          }
          final pdfBytes = Uint8List.fromList([37, 80, 68, 70, 45, 49]);
          final pngBytes = Uint8List.fromList([137, 80, 78, 71]);
          var rasterCalls = 0;
          final result = await PrintService().saveReceiptFallbackFiles(
            pdfBytes,
            'owned',
            timestamp: () => 123,
            rasterize: (bytes) async {
              rasterCalls++;
              expect(bytes, pdfBytes);
              return pngBytes;
            },
          );
          if (IsolatedBetaRuntime.enabled && entry != 'allowed') {
            expect(result.pdfPath, isNull);
            expect(result.imagePath, isNull);
            expect(rasterCalls, 0);
            expect(await sentinel.readAsString(), 'preserve');
            if (entry == 'directory') {
              expect((await outside.list().toList()).map((e) => e.path), [
                sentinel.path,
              ]);
            } else {
              expect(
                await FileSystemEntity.type(
                  entry == 'pdf' ? pdf : png,
                  followLinks: false,
                ),
                FileSystemEntityType.link,
              );
              expect(await File(entry == 'pdf' ? png : pdf).exists(), isFalse);
            }
          } else {
            expect(result.pdfPath, pdf);
            expect(result.imagePath, png);
            expect(rasterCalls, 1);
            expect(await File(pdf).readAsBytes(), pdfBytes);
            expect(await File(png).readAsBytes(), pngBytes);
            // Canonical channel deliberately retains its previous symlink behavior.
            if (entry == 'allowed' || entry == 'directory') {
              expect(await sentinel.readAsString(), 'preserve');
            }
          }
        } finally {
          IsolatedBetaRuntime.resetForTesting();
          PathProviderPlatform.instance = oldPaths;
          HttpOverrides.global = oldHttp;
          await base.delete(recursive: true);
        }
      },
    );
  }
}
