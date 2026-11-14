import '../test/restaurant_tables_screen_test.dart' as floor_screen;
import '../test/ingredient_checkout_settings_screen_test.dart' as mode_settings;
// Isolated packaged-app qualification entrypoint. Not the product entrypoint.
// Requires a separately named *QA.app artifact and explicit launch configuration.
// No native build/run is implied by static analysis of this file.
// Standard `flutter test -d macos` may retain the normal product bundle name and
// will then fail this guard. A future reviewed launch must use a separate QA.app
// built with this entrypoint and preserve CAVE_NATIVE_QA_EXECUTABLE in its process.
// Earlier guarded native runs are recorded in docs/ingredient-refund-acceptance.md.
// Each source increment still requires its own run; this file alone is not evidence.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../test/ingredient_cashier_tender_test.dart' as tender;
import '../test/ingredient_cashier_split_test.dart' as split;
import '../test/ingredient_cashier_screen_test.dart' as screen;
import '../test/ingredient_receipt_dialog_test.dart' as receipt;
import '../test/ingredient_print_policy_test.dart' as print_policy;
import '../test/ingredient_checkout_coordinator_test.dart' as coordinator;
import '../test/mixed_stock_journal_regression_test.dart' as mixed_journal;
import '../test/product_stock_config_test.dart' as stock_config;
import '../test/product_stock_config_screen_test.dart' as stock_config_screen;
import '../test/order_stock_sources_test.dart' as stock_sources;
import '../test/order_stock_atomicity_regression_test.dart' as stock_atomicity;
import '../test/noncash_journal_regression_test.dart' as noncash_journal;
import '../test/noncash_cashier_recovery_test.dart' as noncash_cashier;
import '../test/ingredient_checkout_mode_test.dart' as mode;
import '../test/ingredient_checkout_mode_permissions_test.dart'
    as mode_permissions;
import '../test/ingredient_cashier_bridge_test.dart' as recovery_bridge;

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException(
        'Native ingredient QA forbids network access',
      );
}

/// Fail closed before each suite installs its own disposable fixture path.
/// Never falls back to the normal Restaurants application-support directory.
class _NoApplicationData extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw StateError('Native QA fixture path has not been installed');
}

void _requireSeparateQaRunner() {
  if (!const bool.fromEnvironment('CAVE_NATIVE_INGREDIENT_QA')) {
    throw StateError('Explicit native ingredient QA build flag required');
  }
  if (!Platform.isMacOS) {
    throw UnsupportedError('This qualification entrypoint is macOS-only');
  }
  final expected = Platform.environment['CAVE_NATIVE_QA_EXECUTABLE'];
  if (expected == null ||
      !expected.startsWith('/') ||
      expected.split('/').contains('..')) {
    throw StateError('Explicit absolute QA executable path required');
  }
  final executable = File(expected);
  // An ordinary product executable, flutter_tester, relative path, and symlink
  // alias must not accidentally pass as the independently designated QA app.
  final parts = executable.absolute.path.split('/');
  if (parts.length < 4 ||
      parts[parts.length - 2] != 'MacOS' ||
      parts[parts.length - 3] != 'Contents' ||
      !parts[parts.length - 4].endsWith('QA.app') ||
      executable.resolveSymbolicLinksSync() != expected ||
      File(Platform.resolvedExecutable).resolveSymbolicLinksSync() !=
          expected) {
    throw StateError(
      'Refusing anything except the exact separate native QA app',
    );
  }
}

void main() {
  _requireSeparateQaRunner();
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final previousPaths = PathProviderPlatform.instance;
  final previousHttp = HttpOverrides.current;
  HttpOverrides.global = _NoNetwork();
  PathProviderPlatform.instance = _NoApplicationData();
  const printing = MethodChannel('net.nfet.printing');
  var printingCalls = 0;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(printing, (_) async {
    printingCalls++;
    throw StateError('Native ingredient QA forbids printer access');
  });

  setUp(() {
    printingCalls = 0;
    // Inner suite setup creates fresh system-temp data and selects SQLite FFI
    // before initializing the real application database. No product main(),
    // cloud startup, actual payment provider, or printing path is invoked.
    PathProviderPlatform.instance = _NoApplicationData();
  });
  tearDown(() {
    expect(
      printingCalls,
      0,
      reason: 'No native printer interaction is permitted',
    );
    PathProviderPlatform.instance = _NoApplicationData();
  });
  tearDownAll(() {
    messenger.setMockMethodCallHandler(printing, null);
    PathProviderPlatform.instance = previousPaths;
    HttpOverrides.global = previousHttp;
  });

  const floorOnly = bool.fromEnvironment('CAVE_NATIVE_FLOOR_PLAN_ONLY');
  const whishOnly = bool.fromEnvironment('CAVE_NATIVE_WHISH_ONLY');
  const noncashOnly = bool.fromEnvironment('CAVE_NATIVE_NONCASH_ONLY');
  if ([floorOnly, whishOnly, noncashOnly].where((enabled) => enabled).length > 1) {
    throw StateError('Native QA selectors are mutually exclusive');
  }
  if (floorOnly) {
    group('native isolated TablesScreen and staff signals', floor_screen.main);
    return;
  }

  if (const bool.fromEnvironment('CAVE_NATIVE_WHISH_ONLY')) {
    group(
      'native focused Whish UI diagnosis',
      () => noncash_cashier.main(whishOnly: true),
    );
    return;
  }

  // A bounded rerun retains the same isolation guards and only skips suites
  // already covered by the preserved full-run evidence.
  if (!const bool.fromEnvironment('CAVE_NATIVE_NONCASH_ONLY')) {
    group('native tender and durable payment review', tender.main);
    group('native full and partial table checkout', split.main);
    group('native cashier lifecycle and recovery barriers', screen.main);
    group('native committed receipt viewer', receipt.main);
    group('native fake print policy', print_policy.main);
    group(
      'native SQLite coordinator and atomic local loyalty',
      coordinator.main,
    );
    group('native mixed stock journal and frozen restart', mixed_journal.main);
    group('native persisted product stock configuration', stock_config.main);
    group('native manager product source editor', stock_config_screen.main);
    group('native mixed stock source provenance', stock_sources.main);
    group('native mixed stock atomicity', stock_atomicity.main);
  }
  group('native manager checkout preference controls', mode_settings.main);
  group('native card and due journal accounting', noncash_journal.main);
  group('native card and due cashier recovery', noncash_cashier.main);
  group('native activation-independent mode discovery', mode.main);
  group(
    'native mode permissions and fail-closed settings',
    mode_permissions.main,
  );
  group(
    'native recovery-only authority and table bridge',
    recovery_bridge.main,
  );
}
