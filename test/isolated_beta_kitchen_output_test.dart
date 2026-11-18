import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/services/exact_local_printer.dart';
import 'package:cave_restaurants/core/services/isolated_beta_runtime.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';
import 'package:cave_restaurants/features/restaurant/local_kitchen_print_action.dart';
import 'package:cave_restaurants/features/restaurant/local_print_hardware_screen.dart';
import 'package:cave_restaurants/features/restaurant/local_print_review_screen.dart';
import 'support/isolated_beta_printing_fake.dart';

void _stage(String value) => stdout.writeln('OWNED_KITCHEN_STAGE $value');
String Function()? _diagnostics;
Future<T> _driven<T>(
  WidgetTester tester,
  String label,
  Future<T> Function() work,
) async {
  _stage('$label:start');
  var completed = false;
  final pending = work();
  pending.then<void>(
    (_) {
      completed = true;
    },
    onError: (Object e, StackTrace st) {
      completed = true;
    },
  );
  await _until(tester, () => completed, label: label);
  final result = await pending;
  _stage('$label:done');
  return result;
}

ExactLocalPrinter _trackedPlugin(bool Function() authorize) {
  _stage('actual factory:start');
  final real = ExactLocalPrinter.plugin(authorize: authorize);
  _stage('actual factory:done');
  return ExactLocalPrinter(
    authorize: real.authorize,
    render: (payload) async {
      _stage('render:start');
      final value = await real.render(payload);
      _stage('render:done');
      return value;
    },
    capabilities: () async {
      _stage('capabilities:start');
      final value = await real.capabilities();
      _stage('capabilities:done');
      return value;
    },
    discover: () async {
      _stage('discover:start');
      final value = await real.discover();
      _stage('discover:done');
      return value;
    },
    output: (printer, document) async {
      _stage('output:start (trusted auth SQL already complete)');
      final value = await real.output(printer, document);
      _stage('output:done');
      return value;
    },
  );
}

class _NoNetwork extends HttpOverrides {
  int calls = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('Owned kitchen tests deny HTTP');
  }
}

const _cashier = UserSession(
  id: 2,
  username: 'owned-cashier',
  displayName: 'Synthetic cashier',
  role: 'cashier',
);
const _chef = UserSession(
  id: 3,
  username: 'owned-chef',
  displayName: 'Synthetic chef',
  role: 'kitchen',
);

Future<void> _until(
  WidgetTester tester,
  bool Function() done, {
  String label = 'observable state',
}) async {
  _stage('wait $label:start');
  for (var i = 0; i < 150 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  _stage('wait $label:end done=${done()} ${_diagnostics?.call() ?? ''}');
  expect(
    done(),
    isTrue,
    reason: 'bounded actual SQLite/native-canary operation completes',
  );
}

class _Fixture {
  _Fixture(this.db, this.queue, this.ticket, this.scope);
  final Database db;
  final LocalPrintQueue queue;
  final LocalKitchenTicket ticket;
  final ProviderContainer scope;
  int factoryCalls = 0;
  static Future<_Fixture> open() async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
    );
    await db.rawInsert(
      "INSERT INTO users VALUES(1,'owner',1),(2,'cashier',1),(3,'kitchen',1)",
    );
    await db.execute('CREATE TABLE economic_canary(value TEXT)');
    await db.rawInsert(
      "INSERT INTO economic_canary VALUES('unchanged synthetic business')",
    );
    final queue = LocalPrintQueue(
      db,
      authorize: () => true,
      destinations: {'owned://thermal'},
    );
    await queue.selectDestination(
      actorId: 1,
      role: LocalPrintRole.kitchen,
      destination: 'owned://thermal',
    );
    final ticket = await LocalKitchenTicketStore(db).send(
      operationId: 'owned-print-ticket',
      actorId: 2,
      billSessionId: 'owned-bill',
      expectedRevision: 0,
      tableLabel: 'Synthetic table',
      note: 'Owned fixture only',
      dispatch: const [
        LocalKitchenLine(
          lineId: 'owned-line',
          productId: 1,
          name: 'Synthetic soup حساء',
          quantityMicros: 1000000,
        ),
      ],
    );
    expect(
      (await queue.kitchenStatus(
        actorId: 2,
        ticketId: ticket.ticketId,
      )).disposition,
      KitchenPrintDisposition.queued,
    );
    late _Fixture fixture;
    final scope = ProviderContainer(
      overrides: [
        localPrintQueueFactoryProvider.overrideWithValue(
          (authorize, catalog) =>
              LocalPrintQueue(db, authorize: authorize, destinations: catalog),
        ),
        localPrintHardwareFactoryProvider.overrideWithValue((authorize) {
          fixture.factoryCalls++;
          return _trackedPlugin(authorize);
        }),
      ],
    );
    fixture = _Fixture(db, queue, ticket, scope);
    scope.read(currentUserProvider.notifier).state = _cashier;
    return fixture;
  }

  Future<Map<String, List<Map<String, Object?>>>> snapshot() async {
    final names = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    return {
      for (final row in names)
        row['name'] as String: await db.query(
          row['name'] as String,
          orderBy: 'rowid',
        ),
    };
  }

  Finder get action => find.byKey(ValueKey('kitchen-print-${ticket.ticketId}'));
  Future<void> mount(WidgetTester tester, String locale) async {
    _stage('mount:pumpWidget start');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: Locale(locale),
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(body: LocalKitchenPrintAction(ticket: ticket)),
        ),
      ),
    );
    _stage('mount:pumpWidget done');
    await _until(
      tester,
      () =>
          action.evaluate().isNotEmpty &&
          tester.widget<OutlinedButton>(action).onPressed != null,
    );
  }

  Future<void> close(WidgetTester tester) async {
    _stage('close:unmount start');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    _stage('close:unmount done');
    scope.dispose();
    await _driven(tester, 'close SQL barrier', () => db.rawQuery('SELECT 1'));
    await _driven(tester, 'close SQLite', db.close);
    expect(tester.takeException(), isNull);
    _stage('close:done');
  }

  Future<void> closePlain() async {
    scope.dispose();
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PrintingNativeCanary native;
  late _NoNetwork network;
  HttpOverrides? previousHttp;
  var vaultCalls = 0;
  var nativeDisposeStarted = false;
  const vault = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  setUp(() async {
    nativeDisposeStarted = false;
    native = PrintingNativeCanary()..install();
    _diagnostics =
        () => 'methods=${native.methods} callbacks=${native.callbackStages}';
    // Positive setup canary hits the exact native-channel interception used by
    // the real adapter. Later counts describe application actions only.
    expect((await Printing.info()).directPrint, isTrue);
    expect(native.methods, ['printingInfo']);
    native.methods.clear();
    previousHttp = HttpOverrides.current;
    network = _NoNetwork();
    HttpOverrides.global = network;
    expect(() => HttpClient(), throwsStateError);
    expect(network.calls, 1);
    network.calls = 0;
    vaultCalls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (_) async {
      vaultCalls++;
      throw PlatformException(code: 'owned-vault-denied');
    });
    await expectLater(
      vault.invokeMethod<void>('read', {'key': 'owned-effective-hook'}),
      throwsA(isA<PlatformException>()),
    );
    expect(vaultCalls, 1);
    vaultCalls = 0;
  });
  tearDown(() async {
    if (!nativeDisposeStarted) {
      _stage('plain native.dispose:start');
      await native.dispose();
      _stage('plain native.dispose:done');
    }
    HttpOverrides.global = previousHttp;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vault, null);
    expect(network.calls, 0);
    expect(vaultCalls, 0);
  });

  test(
    'actual plugin factory is refused in beta before any native capability or device call',
    () async {
      final f = await _Fixture.open();
      try {
        final before = await f.snapshot();
        if (IsolatedBetaRuntime.enabled) {
          for (final allowed in [true, false]) {
            expect(
              () => ExactLocalPrinter.plugin(authorize: () => allowed),
              throwsA(isA<IsolatedBetaPrinterRefused>()),
            );
          }
          expect(native.methods, isEmpty);
        } else {
          final adapter = ExactLocalPrinter.plugin(authorize: () => true);
          expect((await adapter.catalog()).single.id, 'owned://thermal');
          expect(native.methods, ['printingInfo', 'listPrinters']);
        }
        expect(await f.snapshot(), before);
      } finally {
        await f.closePlain();
      }
    },
  );
  test(
    'canonical denied session and beta typed refusal never dispatch or mutate queue',
    () async {
      final f = await _Fixture.open();
      try {
        final before = await f.snapshot();
        if (IsolatedBetaRuntime.enabled) {
          expect(
            () => ExactLocalPrinter.plugin(authorize: () => false),
            throwsA(isA<IsolatedBetaPrinterRefused>()),
          );
        } else {
          final adapter = ExactLocalPrinter.plugin(authorize: () => false);
          await expectLater(adapter.catalog(), throwsStateError);
        }
        expect(native.methods, isEmpty);
        expect(await f.snapshot(), before);
      } finally {
        await f.closePlain();
      }
    },
  );
  test(
    'plain actual queued ticket control dispatches once and records one submitted result',
    () async {
      final f = await _Fixture.open();
      try {
        if (IsolatedBetaRuntime.enabled) {
          expect(
            () => _trackedPlugin(() => true),
            throwsA(isA<IsolatedBetaPrinterRefused>()),
          );
          expect(native.methods, isEmpty);
          expect(await f.db.query(LocalPrintQueue.attempts), isEmpty);
        } else {
          final adapter = _trackedPlugin(() => true);
          _stage('plain initialKitchenAttempt:start');
          await f.queue.initialKitchenAttempt(
            actorId: 2,
            ticketId: f.ticket.ticketId,
            attemptId: 'owned-plain-attempt',
            output: adapter.submit,
          );
          _stage('plain initialKitchenAttempt:done');
          expect(native.printJobs, hasLength(1));
          expect(native.printJobs.single['printer'], 'owned://thermal');
          expect(
            (await f.queue.kitchenStatus(
              actorId: 2,
              ticketId: f.ticket.ticketId,
            )).disposition,
            KitchenPrintDisposition.submitted,
          );
          expect(await f.db.query(LocalPrintQueue.attempts), hasLength(1));
          expect(
            (await f.db.query(LocalPrintQueue.results)).single['status'],
            'submitted_not_confirmed',
          );
        }
        expect(
          (await f.db.query('economic_canary')).single['value'],
          'unchanged synthetic business',
        );
      } finally {
        await f.closePlain();
      }
    },
  );
  for (final locale in ['en', 'ar']) {
    testWidgets(
      'real kitchen action $locale keeps beta queued; canonical confirmation still submits once',
      (tester) async {
        _stage('widget fixture.open:start');
        final f = (await tester.runAsync(_Fixture.open))!;
        _stage('widget fixture.open:done');
        _diagnostics =
            () =>
                'factory=${f.factoryCalls} methods=${native.methods} callbacks=${native.callbackStages} text=${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).take(8).toList()}';
        try {
          final before = await _driven(tester, 'snapshot before', f.snapshot);
          await f.mount(tester, locale);
          if (IsolatedBetaRuntime.enabled) {
            expect(
              find.text(
                locale == 'ar'
                    ? 'بيتا معزولة: لا يمكن لهذا الإجراء إرسال مهمة إلى طابعة. تبقى التذكرة في الانتظار.'
                    : 'Isolated Beta: this kitchen action cannot submit to a printer. The ticket remains queued.',
              ),
              findsOneWidget,
            );
            for (var i = 0; i < 3; i++) {
              tester.widget<OutlinedButton>(f.action).onPressed!();
              await tester.pump();
            }
            expect(find.byType(AlertDialog), findsNothing);
            expect(
              find.text(
                locale == 'ar'
                    ? 'لم تُحاول أي عملية إرسال للطابعة. هذه التذكرة ما زالت في الانتظار.'
                    : 'No printer submission was attempted. This ticket remains queued.',
              ),
              findsOneWidget,
            );
            expect(f.factoryCalls, 0);
            expect(native.methods, isEmpty);
            await _driven(tester, 'verify SQL', () async {
              expect(
                (await f.queue.kitchenStatus(
                  actorId: 2,
                  ticketId: f.ticket.ticketId,
                )).disposition,
                KitchenPrintDisposition.queued,
              );
              expect(await f.snapshot(), before);
            });
          } else {
            tester.widget<OutlinedButton>(f.action).onPressed!();
            await _until(
              tester,
              () =>
                  find
                      .byKey(const Key('kitchen-print-confirm'))
                      .evaluate()
                      .isNotEmpty,
              label: 'confirm visible',
            );
            _stage('confirm:visible');
            final confirm = find.byKey(const Key('kitchen-print-confirm'));
            expect(confirm, findsOneWidget);
            _stage('confirm:onPressed start');
            tester.widget<FilledButton>(confirm).onPressed!();
            _stage('confirm:onPressed returned');
            await _until(
              tester,
              () =>
                  find
                      .text(
                        locale == 'ar'
                            ? 'أرسلت؛ خروج الورق غير مؤكد. تتطلب الإعادة مراجعة المدير.'
                            : 'Submitted; paper not confirmed. Reprints require manager review.',
                      )
                      .evaluate()
                      .isNotEmpty &&
                  native.methods.contains('printPdf'),
            );
            expect(f.factoryCalls, 1);
            expect(native.methods.where((m) => m == 'printPdf'), hasLength(1));
            // Canonical canary proves native dispatch/ack, not macOS FFI document transfer.
            expect(native.printJobs.single['printer'], 'owned://thermal');
            await _driven(tester, 'verify SQL', () async {
              expect(
                (await f.queue.kitchenStatus(
                  actorId: 2,
                  ticketId: f.ticket.ticketId,
                )).disposition,
                KitchenPrintDisposition.submitted,
              );
              expect(await f.db.query(LocalPrintQueue.attempts), hasLength(1));
              expect(
                (await f.db.query('economic_canary')).single['value'],
                'unchanged synthetic business',
              );
            });
          }
        } finally {
          _stage('widget finally:start');
          try {
            await f.close(tester);
          } finally {
            nativeDisposeStarted = true;
            await _driven(tester, 'native.dispose', native.dispose);
          }
          _stage('widget finally:done');
        }
      },
    );
  }
  testWidgets(
    'session and permission changes before a stale kitchen action leave all user SQL untouched',
    (tester) async {
      _stage('session fixture.open:start');
      final f = (await tester.runAsync(_Fixture.open))!;
      _stage('session fixture.open:done');
      try {
        final before = await _driven(tester, 'snapshot before', f.snapshot);
        await f.mount(tester, 'en');
        final stale = tester.widget<OutlinedButton>(f.action).onPressed!;
        f.scope.read(currentUserProvider.notifier).state = _chef;
        await tester.pump();
        stale();
        await tester.pump();
        expect(f.action, findsNothing);
        expect(f.factoryCalls, 0);
        expect(native.methods, isEmpty);
        await _driven(tester, 'verify SQL', () async {
          expect(await f.snapshot(), before);
        });
      } finally {
        _stage('session finally:start');
        try {
          await f.close(tester);
        } finally {
          nativeDisposeStarted = true;
          await _driven(tester, 'native.dispose', native.dispose);
        }
        _stage('session finally:done');
      }
    },
  );
}
