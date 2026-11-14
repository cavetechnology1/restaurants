// Separate packaged QA entrypoint only. Never imports or launches product main.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import '../test/support/ingredient_journal_restart_worker.dart' as worker;
import '../test/support/ingredient_cashier_restart_worker.dart' as cashier;

class _DeniedNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw const SocketException('Native restart QA forbids network');
  }
}

class _DeniedPaths extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw StateError('Disposable QA fixture not installed');
}

/// Completion is fail-closed even when package:test reports a teardown error
/// outside integration_test's reportTestException bookkeeping.
class NativeRestartCompletion {
  bool guardsCompleted = false, failed = false;
  void checkGuards(void Function() check) {
    try {
      check();
      guardsCompleted = true;
    } catch (_) {
      failed = true;
      rethrow;
    }
  }

  bool publish(
    bool frameworkPassed,
    bool hasEvidence,
    void Function() writeDone,
  ) {
    if (!frameworkPassed || !hasEvidence || failed || !guardsCompleted) {
      return false;
    }
    writeDone();
    return true;
  }
}

void main() {
  const source = String.fromEnvironment('CAVE_QA_SOURCE_SHA');
  if (!const bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_RESTART_QA') ||
      !Platform.isMacOS ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(source) ||
      Platform.environment['CAVE_QA_SOURCE_SHA'] != source) {
    throw StateError(
      'Explicit native QA build and matching source identity required',
    );
  }
  final expected = Platform.environment['CAVE_NATIVE_QA_EXECUTABLE'];
  if (expected == null ||
      !expected.startsWith('/') ||
      expected.split('/').contains('..') ||
      File(expected).resolveSymbolicLinksSync() != expected ||
      File(Platform.resolvedExecutable).resolveSymbolicLinksSync() !=
          expected) {
    throw StateError('Exact canonical QA executable required');
  }
  final parts = expected.split('/');
  if (parts.length < 4 ||
      parts[parts.length - 2] != 'MacOS' ||
      parts[parts.length - 3] != 'Contents' ||
      !parts[parts.length - 4].endsWith('QA.app')) {
    throw StateError('Separate QA.app required');
  }
  final root = Platform.environment['CAVE_QA_CRASH_ROOT'];
  final token = Platform.environment['CAVE_QA_CRASH_TOKEN'];
  final temp = Directory.systemTemp.resolveSymbolicLinksSync();
  if (root == null ||
      token == null ||
      !RegExp(r'^[a-f0-9]{32}$').hasMatch(token) ||
      !temp.endsWith(
        '/Library/Containers/technology.cave.restaurants.qa/Data/tmp',
      ) ||
      Directory(root).resolveSymbolicLinksSync() != root ||
      !root.startsWith('$temp/restaurants-checkout-crash-') ||
      root.substring(temp.length + 1).contains('/') ||
      FileSystemEntity.isLinkSync('$root/qa-only') ||
      File('$root/qa-only').readAsStringSync() != token) {
    throw StateError('Only marked sandbox QA temporary storage is permitted');
  }
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Map<String, Object?>? evidence;
  final completion = NativeRestartCompletion();
  void failedMarker(Object error) {
    completion.failed = true;
    File('$root/failed.tmp').writeAsStringSync(
      jsonEncode({
        'status': 'failed',
        'pid': pid,
        'token': token,
        'sourceSha': source,
        'boundary': Platform.environment['CAVE_QA_CRASH_CASE'],
        'errorType': error.runtimeType.toString(),
      }),
      flush: true,
    );
    File('$root/failed.tmp').renameSync('$root/failed.json');
  }

  final network = _DeniedNetwork();
  HttpOverrides.global = network;
  var printerCalls = 0;
  PathProviderPlatform.instance = _DeniedPaths();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('net.nfet.printing'), (
        _,
      ) async {
        printerCalls++;
        throw StateError('Printing forbidden');
      });
  tearDown(() {
    try {
      completion.checkGuards(() {
        expect(network.calls, 0, reason: 'No native QA network request');
        expect(printerCalls, 0, reason: 'No native QA printer request');
      });
    } catch (error) {
      failedMarker(error);
      rethrow;
    }
  });
  Future<void> run(Future<Map<String, Object?>> Function() body) async {
    try {
      evidence = await body();
    } catch (error) {
      failedMarker(error);
      rethrow;
    }
  }

  if (Platform.environment['CAVE_QA_CASHIER_UI'] == '1') {
    testWidgets('packaged actual cashier crash boundary', (tester) async {
      await run(() => cashier.runIngredientCashierRestartQa(tester));
    }, timeout: const Timeout(Duration(minutes: 3)));
  } else {
    test('packaged journal crash boundary', () async {
      await run(worker.runIngredientJournalRestartQa);
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
  binding.allTestsPassed.future.then((passed) {
    final published = completion.publish(passed, evidence != null, () {
      File(
        '$root/done.tmp',
      ).writeAsStringSync(jsonEncode(evidence), flush: true);
      File('$root/done.tmp').renameSync('$root/done.json');
    });
    if (!published) {
      failedMarker(StateError('Framework or local guard failure'));
    }
  });
}
