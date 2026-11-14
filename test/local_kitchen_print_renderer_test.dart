import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/local_kitchen_ticket.dart';
import 'package:cave_restaurants/core/services/local_kitchen_print_renderer.dart';
import 'package:cave_restaurants/core/services/exact_local_printer.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic> ticket({int count = 1}) => {
    'version': 1,
    'type': 'local_kitchen_ticket',
    'ticketId': 'fake-ticket',
    'billId': 'fake-bill',
    'revision': 1,
    'table': 'طاولة 12 / Garden',
    'note': 'بدون ملح / No salt',
    'actorId': 1,
    'createdAt': '2026-11-14T00:00:00Z',
    'lines': [
      for (var i = 0; i < count; i++)
        {
          'lineId': 'line-$i',
          'productId': i + 1,
          'name': 'شوربة خضار / Soup $i',
          'note': List.filled(8, 'بدون بصل / no onions').join(' '),
          'quantityMicros': 1250000,
        },
    ],
  };
  test(
    'real bundled fonts render Arabic mixed scripts and fractional ticket locally',
    () async {
      final frozen = jsonEncode(ticket(count: 18));
      final doc = await renderLocalKitchenDocument(frozen);
      expect(doc.bytes.length, greaterThan(5000));
      expect(doc.bytes.length, lessThan(4 * 1024 * 1024));
      final pdf = latin1.decode(doc.bytes);
      expect(pdf, startsWith('%PDF-'));
      expect(pdf, contains('/FontFile2'));
      expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
      expect(doc.widthPoints, closeTo(226.77, .1));
      expect(doc.heightPoints, closeTo(841.89, .1));
      expect(frozen, jsonEncode(ticket(count: 18)));
    },
  );
  test(
    'canonical adapter renders then emits exactly selected fake device',
    () async {
      var outputs = 0;
      final adapter = ExactLocalPrinter(
        authorize: () => true,
        capabilities:
            () async => const PrintingInfo(
              canPrint: true,
              canListPrinters: true,
              directPrint: true,
            ),
        discover:
            () async => [const Printer(url: 'fake-kitchen', name: 'Kitchen')],
        render: renderLocalKitchenDocument,
        output: (printer, doc) async {
          outputs++;
          expect(printer.url, 'fake-kitchen');
          expect(doc.bytes.length, greaterThan(5000));
          return true;
        },
      );
      await adapter.submit(
        LocalPrintEnvelope(
          'job',
          'attempt',
          LocalPrintRole.kitchen,
          'fake-kitchen',
          jsonEncode(ticket()),
          authorizeOutput: () async {},
        ),
      );
      expect(outputs, 1);
    },
  );
  test(
    'cancellation during actual rendering/discovery prevents output after durable reservation',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      try {
        await db.execute(
          'CREATE TABLE users(id INTEGER PRIMARY KEY,role TEXT,is_active INTEGER)',
        );
        await db.rawInsert("INSERT INTO users VALUES(1,'owner',1)");
        final queue = LocalPrintQueue(
          db,
          authorize: () => true,
          destinations: {'fake-kitchen'},
        );
        await queue.selectDestination(
          actorId: 1,
          role: LocalPrintRole.kitchen,
          destination: 'fake-kitchen',
        );
        final store = LocalKitchenTicketStore(db);
        await store.send(
          operationId: 'original',
          actorId: 1,
          billSessionId: 'bill',
          expectedRevision: 0,
          tableLabel: 'طاولة',
          dispatch: const [
            LocalKitchenLine(
              lineId: 'line',
              productId: 1,
              name: 'شوربة',
              quantityMicros: 1250000,
            ),
          ],
        );
        final adapter = ExactLocalPrinter(
          authorize: () => true,
          capabilities:
              () async => const PrintingInfo(
                canPrint: true,
                canListPrinters: true,
                directPrint: true,
              ),
          render: renderLocalKitchenDocument,
          discover: () async {
            await store.transition(
              operationId: 'cancel',
              actorId: 1,
              ticketId: 'original',
              expectedVersion: 1,
              status: 'cancelled',
              reason: 'Fake cancellation during discovery',
            );
            return [const Printer(url: 'fake-kitchen')];
          },
          output: (p, d) async {
            fail('Canceled ticket must not emit');
          },
        );
        await expectLater(
          queue.initialKitchenAttempt(
            actorId: 1,
            ticketId: 'original',
            attemptId: 'reserved',
            output: adapter.submit,
          ),
          throwsStateError,
        );
        expect((await queue.review(actorId: 1)).single['status'], 'unknown');
        expect((await db.query(LocalPrintQueue.attempts)).length, 1);
        expect((await db.query(LocalPrintQueue.results)), isEmpty);
      } finally {
        await db.close();
      }
    },
  );
  test(
    'unsupported schema or malformed exact quantities fail without rendering guess',
    () async {
      for (final key in ['version', 'quantity', 'duplicate']) {
        final data = ticket();
        if (key == 'version') data['version'] = 2;
        if (key == 'quantity') data['lines'][0]['quantityMicros'] = 1.5;
        if (key == 'duplicate') data['lines'].add(data['lines'][0]);
        await expectLater(
          renderLocalKitchenDocument(jsonEncode(data)),
          throwsArgumentError,
        );
      }
    },
  );
}
