// Dedicated fake-data two-engine QA entrypoint. Never imports product main.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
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
        first['locked'] == false && (first['tickets'] as List).length == 1,
        'Child paired read failed',
      );
      await until(
        () async => rendered('QA Chef') && rendered('QA soup'),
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
        (next['tickets'] as List).single['version'] == 2 &&
            (next['tickets'] as List).single['status'] == 'preparing',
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
      await KitchenWindowService.instance.open(
        store: store,
        actor: current,
        currentUser: () => current,
      );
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
        (await db.query(LocalKitchenTicketStore.events)).length == 2,
        'Duplicate kitchen transition',
      );
      current = null;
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
      await db.close();
      completion = {
        'status': 'passed',
        'mainWindowId': window.windowId,
        'childWindowId': advanced['windowId'],
        'childClosed': true,
        'statusEvents': 2,
        'economicUnchanged': true,
        'networkCalls': 0,
        'printerCalls': 0,
        'productPathCalls': 0,
        'child': child,
      };
    } finally {
      await KitchenWindowService.instance.close();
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
