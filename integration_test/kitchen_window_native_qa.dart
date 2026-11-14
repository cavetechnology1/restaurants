// Dedicated fake-data two-engine QA entrypoint. Never imports product main.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';
import 'package:cave_restaurants/core/services/local_kitchen_fulfillment.dart';
import 'package:cave_restaurants/features/restaurant/local_kitchen_board_screen.dart';
import 'package:cave_restaurants/features/restaurant/local_kitchen_recovery_panel.dart';
import 'package:cave_restaurants/features/restaurant/local_print_review_screen.dart';
import 'package:cave_restaurants/features/restaurant/local_print_hardware_screen.dart';

import 'package:window_manager/window_manager.dart';
import 'package:cave_restaurants/features/customer_display/customer_display_window_app.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:flutter/services.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_protocol.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_service.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_app.dart';

int printerCalls = 0, pathCalls = 0;

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw const SocketException('QA network forbidden');
  }
}

class _NoPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async {
    pathCalls++;
    throw StateError('QA product storage forbidden');
  }
}

class _Messenger implements BinaryMessenger {
  _Messenger(this.delegate);
  final BinaryMessenger delegate;
  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    if (channel == 'net.nfet.printing') {
      printerCalls++;
      throw StateError('QA printer forbidden');
    }
    return delegate.send(channel, message);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      delegate.setMessageHandler(channel, handler);
  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) async {
    ServicesBinding.instance.channelBuffers.push(channel, data, (reply) {
      callback?.call(reply);
    });
  }
}

class _QaBinding extends WidgetsFlutterBinding {
  @override
  BinaryMessenger createBinaryMessenger() =>
      _Messenger(super.createBinaryMessenger());
}

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> until(Future<bool> Function() predicate, String message) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(end)) {
    if (await predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError(message);
}

bool rendered(String value) {
  var found = false;
  void visit(Element e) {
    final w = e.widget;
    if (w is Text && (w.data ?? '').contains(value)) found = true;
    e.visitChildren(visit);
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visit(root);
  return found;
}

Element? findElement(bool Function(Widget) match) {
  Element? found;
  void visit(Element e) {
    if (match(e.widget)) found = e;
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

Future<void> activate(Key key) async {
  await until(
    () async =>
        findElement(
          (w) => w.key == key && w is ButtonStyleButton && w.onPressed != null,
        ) !=
        null,
    'Actual enabled widget missing: $key',
  );
  final e = findElement((w) => w.key == key && w is ButtonStyleButton)!;
  (e.widget as ButtonStyleButton).onPressed!();
  await Future<void>.delayed(const Duration(milliseconds: 100));
}

Future<void> main() async {
  const source = String.fromEnvironment('CAVE_QA_SOURCE_SHA');
  final expected = Platform.environment['CAVE_NATIVE_QA_EXECUTABLE'];
  final root = Platform.environment['CAVE_KITCHEN_QA_ROOT'];
  final token = Platform.environment['CAVE_KITCHEN_QA_TOKEN'];
  check(
    const bool.fromEnvironment('CAVE_NATIVE_KITCHEN_WINDOW_QA') &&
        Platform.isMacOS &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(source) &&
        Platform.environment['CAVE_QA_SOURCE_SHA'] == source,
    'Explicit matching QA build required',
  );
  check(
    expected != null &&
        expected.startsWith('/') &&
        !expected.split('/').contains('..') &&
        File(expected).resolveSymbolicLinksSync() == expected &&
        File(Platform.resolvedExecutable).resolveSymbolicLinksSync() ==
            expected,
    'Exact QA executable required',
  );
  final parts = expected!.split('/');
  check(
    parts.length > 4 &&
        parts[parts.length - 2] == 'MacOS' &&
        parts[parts.length - 3] == 'Contents' &&
        parts[parts.length - 4].endsWith('QA.app'),
    'Separate QA bundle required',
  );
  final temp = Directory.systemTemp.resolveSymbolicLinksSync();
  check(
    root != null &&
        token != null &&
        RegExp(r'^[a-f0-9]{32}$').hasMatch(token) &&
        temp.endsWith(
          '/Library/Containers/technology.cave.restaurants.qa/Data/tmp',
        ) &&
        root.startsWith('$temp/restaurants-kitchen-window-qa-') &&
        !root.substring(temp.length + 1).contains('/') &&
        Directory(root).resolveSymbolicLinksSync() == root &&
        !FileSystemEntity.isLinkSync('$root/qa-only') &&
        File('$root/qa-only').readAsStringSync() == token,
    'Owned QA root required',
  );
  void marker(String name, Map<String, Object?> values) {
    File('$root/$name.tmp').writeAsStringSync(
      jsonEncode({
        'token': token,
        'sourceSha': source,
        'pid': pid,
        'executable': expected,
        ...values,
      }),
      flush: true,
    );
    File('$root/$name.tmp').renameSync('$root/$name.json');
  }

  final network = _NoNetwork();
  HttpOverrides.global = network;
  PathProviderPlatform.instance = _NoPaths();
  _QaBinding();
  try {
    final window = await WindowController.fromCurrentEngine();
    final previewMode = Platform.environment['CAVE_CUSTOMER_PREVIEW_QA'];
    final mainBoard = Platform.environment['CAVE_MAIN_BOARD_QA'] == '1';
    check(!mainBoard || previewMode == null, 'Exclusive QA mode required');
    if (previewMode != null) {
      check(['ipc', 'native'].contains(previewMode), 'Unknown preview QA mode');
      check(
        Platform.environment['CAVE_DISPLAY_DEMO_SHOTS'] == null,
        'No screenshot output allowed',
      );
      final control = WindowMethodChannel(
        'qa/customer-preview/$token',
        mode: ChannelMode.bidirectional,
      );
      if (window.arguments.isNotEmpty) {
        final args = CustomerDisplayWindowArgs.tryParse(window.arguments);
        check(
          args != null &&
              args.preview &&
              args.bounds == null &&
              args.config.shopName == 'QA preview only' &&
              args.config.logoPath == null &&
              args.config.promoImages.isEmpty &&
              args.config.shopUrl == null,
          'Only fake preview args accepted',
        );
        await runCustomerDisplayWindow(args!);
        await control.setMethodCallHandler((call) async {
          check(
            call.method == 'native-close' && call.arguments == token,
            'Unknown QA control',
          );
          marker('customer-native-close', {'windowId': window.windowId});
          // Exercises native windowShouldClose delegate (no redundant Dart listener).
          await windowManager.close();
          return null;
        });
        check(
          await control
                  .invokeMethod('pair-check', token)
                  .timeout(const Duration(seconds: 5)) ==
              'paired',
          'QA preview control pair not registered',
        );
        await until(
          () async => rendered('QA preview only'),
          'Preview not rendered',
        );
        check(
          network.calls == 0 && printerCalls == 0 && pathCalls == 0,
          'Child forbidden effect',
        );
        marker('customer-ready', {
          'windowId': window.windowId,
          'databaseOpened': false,
          'renderedPreview': true,
          'pairedControl': true,
          'networkCalls': 0,
          'printerCalls': 0,
          'productPathCalls': 0,
        });
        return;
      }
      // Bidirectional callers must register; construction alone does not pair.
      await control.setMethodCallHandler((call) async {
        check(
          call.method == 'pair-check' && call.arguments == token,
          'Unknown child QA control',
        );
        return 'paired';
      });
      runApp(const MaterialApp(home: Scaffold(body: Text('QA parent alive'))));
      final child = await WindowController.create(
        WindowConfiguration(
          hiddenAtLaunch: true,
          arguments:
              CustomerDisplayWindowArgs(
                preview: true,
                bounds: null,
                config: const DisplayConfig(shopName: 'QA preview only'),
              ).encode(),
        ),
      );
      await until(
        () async => File('$root/customer-ready.json').existsSync(),
        'Preview did not become ready',
      );
      final ready =
          jsonDecode(File('$root/customer-ready.json').readAsStringSync())
              as Map;
      check(
        ready['token'] == token &&
            ready['sourceSha'] == source &&
            ready['windowId'] == child.windowId &&
            child.windowId != window.windowId,
        'Foreign preview engine',
      );
      final channel = WindowMethodChannel(
        '$customerDisplayChannelName/preview',
        mode: ChannelMode.unidirectional,
      );
      check(
        await channel
                .invokeMethod('ping')
                .timeout(const Duration(seconds: 5)) ==
            'pong',
        'Preview IPC not ready',
      );
      try {
        if (previewMode == 'ipc') {
          await channel
              .invokeMethod('close')
              .timeout(const Duration(seconds: 3));
        } else {
          await control
              .invokeMethod('native-close', token)
              .timeout(const Duration(seconds: 3));
        }
      } on TimeoutException {
        // Closing destroys the receiving engine; the actual removal below is required.
      }
      await until(
        () async =>
            !(await WindowController.getAll()).any(
              (w) => w.windowId == child.windowId,
            ),
        'Preview did not close',
      );
      final windows = await WindowController.getAll();
      check(
        windows.any((w) => w.windowId == window.windowId) &&
            rendered('QA parent alive'),
        'Parent did not survive preview closure',
      );
      check(
        network.calls == 0 && printerCalls == 0 && pathCalls == 0,
        'Main forbidden effect',
      );
      if (previewMode == 'native') {
        final native =
            jsonDecode(
                  File('$root/customer-native-close.json').readAsStringSync(),
                )
                as Map;
        check(
          native['token'] == token &&
              native['sourceSha'] == source &&
              native['windowId'] == child.windowId,
          'Native close not observed',
        );
      }
      await control.setMethodCallHandler(null);
      marker('done', {
        'status': 'passed',
        'mode': previewMode,
        'mainWindowId': window.windowId,
        'childWindowId': child.windowId,
        'childClosed': true,
        'parentRendered': true,
        'databaseOpened': false,
        'networkCalls': 0,
        'printerCalls': 0,
        'productPathCalls': 0,
        'child': ready,
      });
      return;
    }
    if (window.arguments.isNotEmpty) {
      // No SQLite initialization or product auth in this engine, even on errors.
      final args = KitchenWindowArgs.decode(window.arguments);
      await runKitchenWindow(args);
      final channel = WindowMethodChannel(
        args.channel,
        mode: ChannelMode.bidirectional,
      );
      Future<Map> request(String name, Map<String, Object?> data) async =>
          Map.from(
            await channel
                    .invokeMethod(
                      name,
                      jsonEncode({'token': args.token, ...data}),
                    )
                    .timeout(const Duration(seconds: 5))
                as Map,
          );
      final first = await request('list', {});
      check(
        first['locked'] == false &&
            (first['tickets'] as List).length == (mainBoard ? 2 : 1),
        'Child paired read failed',
      );
      await until(
        () async =>
            rendered(mainBoard ? 'QA Owner' : 'QA Chef') && rendered('QA soup'),
        'Child board did not render original staff/ticket',
      );
      final command = {
        'operation': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        'ticket': 'qa-ticket',
        'version': 1,
        'status': 'preparing',
      };
      check(
        (await request('advance', command))['ok'] == true,
        'Child transition failed',
      );
      check(
        (await request('advance', command))['ok'] == true,
        'Exact retry failed',
      );
      final next = await request('list', {});
      check(
        (next['tickets'] as List).singleWhere(
                  (t) => t['id'] == 'qa-ticket',
                )['version'] ==
                2 &&
            (next['tickets'] as List).singleWhere(
                  (t) => t['id'] == 'qa-ticket',
                )['status'] ==
                'preparing',
        'Wrong child status',
      );
      marker('child-advanced', {
        'windowId': window.windowId,
        'binding': args.token,
        'status': 'advanced',
        'databaseOpened': false,
      });
      await until(
        () async => (await request('list', {}))['locked'] == true,
        'Main session did not lock IPC',
      );
      await until(
        () async => rendered('Kitchen locked') && !rendered('QA soup'),
        'Locked child retained ticket content',
      );
      check(
        network.calls == 0 && printerCalls == 0 && pathCalls == 0,
        'Child forbidden effect',
      );
      marker('child-done', {
        'windowId': window.windowId,
        'binding': args.token,
        'status': 'passed',
        'networkCalls': 0,
        'printerCalls': 0,
        'productPathCalls': 0,
        'databaseOpened': false,
        'renderedLock': true,
      });
      return;
    }
    runApp(
      const MaterialApp(
        home: Scaffold(body: Center(child: Text('Isolated kitchen window QA'))),
      ),
    );
    sqfliteFfiInit();
    Map<String, Object?>? completion;
    ProviderContainer? boardScope;
    var hardwareRequests = 0;
    final db = await databaseFactoryFfi.openDatabase('$root/fake-kitchen.db');
    try {
      await db.execute(
        'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
      );
      await db.insert('users', {'id': 1, 'role': 'kitchen', 'is_active': 1});
      await db.insert('users', {'id': 2, 'role': 'owner', 'is_active': 1});
      const economic = [
        'orders',
        'order_items',
        'order_tenders',
        'products',
        'table_tabs',
        'ingredient_ledger',
      ];
      for (final table in economic) {
        await db.execute(
          'CREATE TABLE $table(id INTEGER PRIMARY KEY, marker TEXT)',
        );
        await db.insert(table, {'id': 1, 'marker': 'unchanged'});
      }
      final store = LocalKitchenTicketStore(db);
      final queue = LocalPrintQueue(
        db,
        authorize: () => true,
        destinations: {'fake-kitchen'},
      );
      if (mainBoard) {
        await queue.selectDestination(
          actorId: 2,
          role: LocalPrintRole.kitchen,
          destination: 'fake-kitchen',
        );
      }
      await store.send(
        operationId: 'qa-ticket',
        actorId: 2,
        billSessionId: 'qa-bill',
        expectedRevision: 0,
        tableLabel: 'QA table',
        dispatch: [
          const LocalKitchenLine(
            lineId: 'qa-line',
            productId: 1,
            name: 'QA soup',
            quantityMicros: 1000000,
          ),
        ],
      );
      UserSession? current = const UserSession(
        id: 1,
        username: 'qa-chef',
        displayName: 'QA Chef',
        role: 'kitchen',
      );
      if (mainBoard) {
        current = const UserSession(
          id: 2,
          username: 'qa-owner',
          displayName: 'QA Owner',
          role: 'owner',
        );
        boardScope = ProviderContainer(
          overrides: [
            localKitchenTicketStoreProvider.overrideWithValue(store),
            localKitchenRecoveryStoreFactoryProvider.overrideWithValue(
              (authorize) =>
                  LocalKitchenFulfillmentStore(db, authorize: authorize),
            ),
            localPrintQueueFactoryProvider.overrideWithValue(
              (authorize, catalog) => LocalPrintQueue(
                db,
                authorize: authorize,
                destinations: catalog,
              ),
            ),
            localPrintHardwareFactoryProvider.overrideWithValue((authorize) {
              hardwareRequests++;
              throw StateError('QA hardware access forbidden');
            }),
          ],
        );
        boardScope.read(currentUserProvider.notifier).state = current;
        runApp(
          UncontrolledProviderScope(
            container: boardScope,
            child: const MaterialApp(
              home: Scaffold(body: LocalKitchenBoardScreen()),
            ),
          ),
        );
        await activate(const ValueKey('kitchen-print-qa-ticket'));
        await until(
          () async =>
              rendered('Print kitchen ticket?') && rendered('fake-kitchen'),
          'Print confirmation not rendered',
        );
        final cancel = findElement(
          (w) =>
              w is TextButton &&
              w.child is Text &&
              (w.child as Text).data == 'Cancel',
        );
        check(cancel != null, 'Actual print Cancel missing');
        (cancel!.widget as TextButton).onPressed!();
        await until(
          () async => !rendered('Print kitchen ticket?'),
          'Print dialog not canceled',
        );
        check(
          (await db.query(LocalPrintQueue.attempts)).isEmpty &&
              hardwareRequests == 0,
          'Cancel attempted printing',
        );
        await queue.clearDestination(actorId: 2, role: LocalPrintRole.kitchen);
        await store.send(
          operationId: 'qa-screen-only',
          actorId: 2,
          billSessionId: 'qa-screen-bill',
          expectedRevision: 0,
          tableLabel: 'Screen only',
          dispatch: const [
            LocalKitchenLine(
              lineId: 'screen-line',
              productId: 2,
              name: 'QA salad',
              quantityMicros: 1000000,
            ),
          ],
        );
        await until(
          () async => rendered(
            'Chef screen only; no printer was assigned to this ticket.',
          ),
          'Board-only status not rendered',
        );
        check(
          findElement(
                (w) => w.key == const ValueKey('kitchen-print-qa-screen-only'),
              ) ==
              null,
          'Board-only print action offered',
        );
        await activate(const Key('local-kitchen-open-window'));
        await until(
          () async => rendered('QA Owner'),
          'Named operator confirmation missing',
        );
        await activate(const Key('kitchen-window-confirm'));
      } else {
        await KitchenWindowService.instance.open(
          store: store,
          actor: current,
          currentUser: () => current,
        );
      }
      await until(
        () async => File('$root/child-advanced.json').existsSync(),
        'Child did not advance',
      );
      final advanced =
          jsonDecode(File('$root/child-advanced.json').readAsStringSync())
              as Map;
      check(
        advanced['token'] == token && advanced['sourceSha'] == source,
        'Foreign child marker',
      );
      final children =
          (await WindowController.getAll())
              .where((w) => w.windowId == advanced['windowId'])
              .toList();
      check(
        children.length == 1 && children.single.windowId != window.windowId,
        'Not a real separate engine',
      );
      final args = KitchenWindowArgs.decode(children.single.arguments);
      check(args.token == advanced['binding'], 'Child binding mismatch');
      check(
        (await db.query(LocalKitchenTicketStore.events)).length ==
            (mainBoard ? 3 : 2),
        'Duplicate kitchen transition',
      );
      current = null;
      boardScope?.read(currentUserProvider.notifier).state = null;
      await until(
        () async => File('$root/child-done.json').existsSync(),
        'Child did not clear after session lock',
      );
      final child =
          jsonDecode(File('$root/child-done.json').readAsStringSync()) as Map;
      check(
        child['token'] == token &&
            child['sourceSha'] == source &&
            child['windowId'] == advanced['windowId'] &&
            child['renderedLock'] == true &&
            child['databaseOpened'] == false,
        'Invalid child completion',
      );
      await KitchenWindowService.instance.close();
      await until(
        () async =>
            !(await WindowController.getAll()).any(
              (w) => w.windowId == advanced['windowId'],
            ),
        'Owned child did not close',
      );
      for (final table in economic) {
        final rows = await db.query(table);
        check(
          rows.length == 1 && rows.single['marker'] == 'unchanged',
          'Economic records changed',
        );
      }
      check(
        network.calls == 0 && printerCalls == 0 && pathCalls == 0,
        'Main forbidden effect',
      );
      if (mainBoard) {
        check(
          (await db.query(LocalPrintQueue.attempts)).isEmpty &&
              hardwareRequests == 0,
          'Unexpected print activity',
        );
        check(
          (await db.query(LocalPrintQueue.jobs)).length == 1,
          'Wrong frozen print job count',
        );
        runApp(const SizedBox.shrink());
        await Future<void>.delayed(const Duration(milliseconds: 100));
        boardScope?.dispose();
        boardScope = null;
      }
      await db.close();
      completion = {
        'status': 'passed',
        'mainWindowId': window.windowId,
        'childWindowId': advanced['windowId'],
        'childClosed': true,
        'statusEvents': mainBoard ? 3 : 2,
        if (mainBoard) 'mainBoard': true,
        if (mainBoard) 'printCancel': true,
        if (mainBoard) 'screenOnly': true,
        if (mainBoard) 'printAttempts': 0,
        if (mainBoard) 'hardwareRequests': hardwareRequests,
        'economicUnchanged': true,
        'networkCalls': 0,
        'printerCalls': 0,
        'productPathCalls': 0,
        'child': child,
      };
    } finally {
      await KitchenWindowService.instance.close();
      if (boardScope != null) {
        runApp(const SizedBox.shrink());
        await Future<void>.delayed(const Duration(milliseconds: 100));
        boardScope.dispose();
      }
      if (db.isOpen) await db.close();
    }
    marker('done', completion);
  } catch (error) {
    marker('failed', {
      'status': 'failed',
      'errorType': error.runtimeType.toString(),
      'message': error.toString(),
    });
    rethrow;
  }
}
