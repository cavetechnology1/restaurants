import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_protocol.dart';
import 'package:cave_restaurants/features/restaurant/kitchen_window/kitchen_window_app.dart';

void main() {
  final token = List.filled(64, 'a').join();
  final operation = List.filled(32, 'b').join();
  Map<String, Object?> command() => {
    'token': token,
    'operation': operation,
    'ticket': 'ticket1',
    'version': 1,
    'status': 'preparing',
  };
  test(
    'secondary startup never falls through malformed or unknown arguments',
    () async {
      var kitchens = 0, customers = 0, rejects = 0, tillStarts = 0;
      Future<void> dispatch(String raw, {bool throwChild = false}) async {
        final handled = await dispatchSecondaryWindowArguments(
          raw,
          kitchen: (_) async {
            kitchens++;
            if (throwChild) throw StateError('child initialization failed');
          },
          customer: (value) async {
            if (value == 'customer-valid') {
              customers++;
              return true;
            }
            return false;
          },
          rejected: () {
            rejects++;
          },
        );
        if (!handled) tillStarts++;
      }

      await dispatch('');
      expect(tillStarts, 1);
      for (final raw in [
        '{',
        '{"type":"local_kitchen_window"',
        '{}',
        ' ',
        '{"type":"unknown"}',
        KitchenWindowArgs('bad', 'Fake', null).encode(),
      ]) {
        await dispatch(raw);
      }
      expect(rejects, 6);
      expect(tillStarts, 1);
      expect(kitchens, 0);
      await dispatch('customer-valid');
      expect(customers, 1);
      expect(tillStarts, 1);
      await dispatch(KitchenWindowArgs(token, 'Fake', null).encode());
      expect(kitchens, 1);
      await dispatch(
        KitchenWindowArgs(token, 'Fake', null).encode(),
        throwChild: true,
      );
      expect(rejects, 7);
      expect(tillStarts, 1);
    },
  );
  test(
    'argument bounds and token fail closed, same-screen fallback explicit',
    () {
      final a = KitchenWindowArgs(token, 'Fake Chef', null);
      expect(KitchenWindowArgs.decode(a.encode()).bounds, isNull);
      expect(
        () => KitchenWindowArgs.decode(
          jsonEncode({
            'type': kitchenWindowType,
            'token': 'bad',
            'staff': 'chef',
          }),
        ),
        throwsFormatException,
      );
      expect(
        () => KitchenWindowArgs.decode(
          jsonEncode({
            'type': kitchenWindowType,
            'token': token,
            'staff': 'chef',
            'bounds': [0, 0, -1, 100],
          }),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'identity cannot be supplied or cancellation expanded through child',
    () async {
      int writes = 0;
      final g = KitchenWindowGateway(
        token: token,
        canAdvance: true,
        authorized: () => true,
        read: () async => [],
        transition: (a, b, c, d) async {
          writes++;
        },
      );
      for (final c in [
        {...command(), 'actorId': 1},
        {...command(), 'status': 'cancelled'},
        {...command(), 'token': 'other'},
        {...command(), 'version': 0},
      ]) {
        await expectLater(
          g.handle('advance', jsonEncode(c)),
          throwsFormatException,
        );
      }
      expect(writes, 0);
      await expectLater(g.handle('delete', '{}'), throwsFormatException);
    },
  );
  test('read-only staff cannot advance even with forged command', () async {
    var writes = 0;
    final g = KitchenWindowGateway(
      token: token,
      authorized: () => true,
      read: () async => [],
      transition: (a, b, c, d) async {
        writes++;
      },
    );
    expect(
      (await g.handle('list', jsonEncode({'token': token})))['canAdvance'],
      false,
    );
    await expectLater(
      g.handle('advance', jsonEncode(command())),
      throwsStateError,
    );
    expect(writes, 0);
  });
  test(
    'stale session after awaited read permanently clears authority',
    () async {
      bool valid = true;
      final wait = Completer<List<Map<String, Object?>>>();
      final g = KitchenWindowGateway(
        token: token,
        canAdvance: true,
        authorized: () => valid,
        read: () => wait.future,
        transition: (a, b, c, d) async {},
      );
      final pending = g.handle('list', jsonEncode({'token': token}));
      valid = false;
      wait.complete([
        {'id': 'private'},
      ]);
      expect(await pending, {'locked': true});
      valid = true;
      expect(await g.handle('list', jsonEncode({'token': token})), {
        'locked': true,
      });
    },
  );
  test(
    'repeated touch serialized; late session invalidates response',
    () async {
      bool valid = true;
      int writes = 0;
      final wait = Completer<void>();
      final g = KitchenWindowGateway(
        token: token,
        canAdvance: true,
        authorized: () => valid,
        read: () async => [],
        transition: (a, b, c, d) async {
          writes++;
          await wait.future;
        },
      );
      final first = g.handle('advance', jsonEncode(command()));
      await expectLater(
        g.handle('advance', jsonEncode(command())),
        throwsStateError,
      );
      valid = false;
      wait.complete();
      expect(await first, {'locked': true});
      expect(writes, 1);
    },
  );
  test(
    'locale argument preserves legacy default and accepts only English/Arabic',
    () {
      final legacy =
          jsonDecode(KitchenWindowArgs(token, 'Fake', null).encode())
              as Map<String, dynamic>;
      legacy.remove('language');
      expect(KitchenWindowArgs.decode(jsonEncode(legacy)).language, 'en');
      expect(
        KitchenWindowArgs.decode(
          KitchenWindowArgs(token, 'طاهٍ', null, language: 'ar').encode(),
        ).language,
        'ar',
      );
      legacy['language'] = 'untrusted';
      expect(
        () => KitchenWindowArgs.decode(jsonEncode(legacy)),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'Arabic chef board is RTL and retains uncertainty through refresh',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(480, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final locked = ValueNotifier(false);
      addTearDown(locked.dispose);
      final commands = <Map<String, Object?>>[];
      Future<dynamic> request(String method, Map<String, Object?> data) async {
        if (method == 'list') {
          return {
            'locked': false,
            'canAdvance': true,
            'tickets': [
              {
                'id': 'ar-ticket',
                'version': 1,
                'table': 'طاولة ١',
                'note': '',
                'status': 'queued',
                'lines': [
                  {'name': 'حساء تجريبي', 'note': 'دون ملح', 'quantity': 1},
                ],
              },
            ],
          };
        }
        commands.add(Map.of(data));
        if (commands.length == 1) throw StateError('Fake lost reply');
        return {'locked': false, 'ok': true};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: KitchenWindowBoard(
              args: KitchenWindowArgs(
                token,
                'طاهٍ تجريبي',
                null,
                language: 'ar',
              ),
              locked: locked,
              request: request,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        Directionality.of(tester.element(find.textContaining('المطبخ المحلي'))),
        TextDirection.rtl,
      );
      expect(find.textContaining('بانتظار التحضير'), findsOneWidget);
      final action = find.text('تحديد الحالة: قيد التحضير');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('لم تتأكد الحالة'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.textContaining('لم تتأكد الحالة'), findsOneWidget);
      final retry = find.text('إعادة محاولة عملية الحالة نفسها');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pump();
      await tester.pump();
      expect(commands, hasLength(2));
      expect(commands[0], commands[1]);
      locked.value = true;
      await tester.pump();
      expect(find.textContaining('حساء تجريبي'), findsNothing);
      expect(find.textContaining('المطبخ مقفل'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('malformed nested IPC clears board without widget exception', (
    tester,
  ) async {
    final locked = ValueNotifier(false);
    addTearDown(locked.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: KitchenWindowBoard(
          args: KitchenWindowArgs(token, 'Fake', null),
          locked: locked,
          request:
              (m, a) async => {
                'locked': false,
                'tickets': [
                  {
                    'id': 't',
                    'version': 1,
                    'table': 'T',
                    'note': '',
                    'status': 'queued',
                    'lines': 'malformed',
                  },
                ],
              },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Disconnected'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('same operation retry and session lock hides tickets', (
    tester,
  ) async {
    final locked = ValueNotifier(false);
    addTearDown(locked.dispose);
    final commands = <Map<String, Object?>>[];
    Future<dynamic> request(String method, Map<String, Object?> data) async {
      if (method == 'list') {
        return {
          'locked': false,
          'canAdvance': true,
          'tickets': [
            {
              'id': 't1',
              'version': 1,
              'table': 'FAKE TABLE',
              'note': '',
              'status': 'queued',
              'lines': [
                {'name': 'FAKE FOOD', 'note': '', 'quantity': 1},
              ],
            },
          ],
        };
      }
      commands.add(Map.of(data));
      if (commands.length == 1) throw StateError('lost reply');
      return {'locked': false, 'ok': true};
    }

    await tester.pumpWidget(
      MaterialApp(
        home: KitchenWindowBoard(
          args: KitchenWindowArgs(token, 'Fake Chef', null),
          locked: locked,
          request: request,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Fake Chef'), findsOneWidget);
    await tester.tap(find.text('Mark preparing'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Retry same status operation'));
    await tester.pump();
    await tester.pump();
    expect(commands, hasLength(2));
    expect(commands[0], commands[1]);
    locked.value = true;
    await tester.pump();
    expect(find.textContaining('FAKE FOOD'), findsNothing);
    expect(find.textContaining('Kitchen locked'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
