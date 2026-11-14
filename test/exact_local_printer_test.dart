import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/printing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cave_restaurants/core/services/exact_local_printer.dart';
import 'package:cave_restaurants/core/services/local_print_document.dart';
import 'package:cave_restaurants/core/services/local_print_queue.dart';

void main() {
  LocalPrintDocument document() => LocalPrintDocument.fromPdf(
    title: 'Fake kitchen',
    bytes: Uint8List.fromList(utf8.encode('%PDF-1.4\nFake fixture only')),
    widthPoints: 226,
    heightPoints: 500,
  );
  LocalPrintEnvelope envelope([String id = 'os-kitchen']) => LocalPrintEnvelope(
    'job',
    'attempt',
    LocalPrintRole.kitchen,
    id,
    document().encode(),
    authorizeOutput: () async {},
  );
  const supported = PrintingInfo(
    directPrint: true,
    canListPrinters: true,
    canPrint: true,
  );
  late ExactLocalPrinter adapter;
  late List<Printer> printers;
  late List<String> calls;
  var authorized = true, accepted = true, discoverCount = 0;
  setUp(() {
    authorized = true;
    accepted = true;
    discoverCount = 0;
    calls = [];
    printers = [
      const Printer(url: 'os-cash', name: 'Same label', isDefault: true),
      const Printer(url: 'os-kitchen', name: 'Same label'),
    ];
    adapter = ExactLocalPrinter(
      capabilities: () async => supported,
      discover: () async {
        discoverCount++;
        return printers;
      },
      authorize: () => authorized,
      output: (p, d) async {
        calls.add(p.url);
        expect(d.digest, document().digest);
        return accepted;
      },
    );
  });
  test(
    'missing trusted final guard rejects before discovery or output',
    () async {
      await expectLater(
        adapter.submit(
          LocalPrintEnvelope(
            'job',
            'attempt',
            LocalPrintRole.kitchen,
            'os-kitchen',
            document().encode(),
          ),
        ),
        throwsStateError,
      );
      expect(discoverCount, 0);
      expect(calls, isEmpty);
    },
  );
  test(
    'catalog preserves opaque exact IDs despite duplicate labels; no output on discovery',
    () async {
      final catalog = await adapter.catalog();
      expect(catalog.map((p) => p.id), ['os-cash', 'os-kitchen']);
      expect(calls, isEmpty);
      await adapter.submit(envelope());
      expect(calls, ['os-kitchen']);
      expect(discoverCount, 2);
    },
  );
  test(
    'missing selected device never uses default or identical display name',
    () async {
      printers.removeLast();
      await expectLater(adapter.submit(envelope()), throwsStateError);
      expect(calls, isEmpty);
    },
  );
  test('unavailable selected device not listed and cannot emit', () async {
    printers = [const Printer(url: 'os-kitchen', isAvailable: false)];
    expect(await adapter.catalog(), isEmpty);
    await expectLater(adapter.submit(envelope()), throwsStateError);
    expect(calls, isEmpty);
  });
  test('duplicate device IDs fail closed before any output', () async {
    printers.add(const Printer(url: 'os-kitchen', name: 'Another name'));
    await expectLater(adapter.catalog(), throwsStateError);
    await expectLater(adapter.submit(envelope()), throwsStateError);
    expect(calls, isEmpty);
  });
  test(
    'unsupported direct printing does not discover or open a dialog',
    () async {
      adapter = ExactLocalPrinter(
        capabilities: () async => const PrintingInfo(),
        discover: () async {
          fail('Must not discover');
        },
        authorize: () => true,
        output: (p, d) async {
          fail('Must not output');
        },
      );
      await expectLater(adapter.catalog(), throwsStateError);
      await expectLater(adapter.submit(envelope()), throwsStateError);
    },
  );
  test('session changes during discovery prevent emission', () async {
    adapter = ExactLocalPrinter(
      capabilities: () async => supported,
      discover: () async {
        authorized = false;
        return printers;
      },
      authorize: () => authorized,
      output: (p, d) async {
        fail('Must not emit');
      },
    );
    await expectLater(adapter.submit(envelope()), throwsStateError);
  });
  test(
    'negative output response is uncertain and never automatically retried',
    () async {
      accepted = false;
      await expectLater(adapter.submit(envelope()), throwsStateError);
      expect(calls, ['os-kitchen']);
    },
  );
  test(
    'frozen bytes copied and digest/format validated before discovery',
    () async {
      final bytes = Uint8List.fromList(utf8.encode('%PDF-1.4\nOriginal'));
      final frozen = LocalPrintDocument.fromPdf(
        title: 'Fake',
        bytes: bytes,
        widthPoints: 226,
        heightPoints: 500,
      );
      final hash = frozen.digest;
      bytes[6] = 0;
      frozen.bytes[6] = 0;
      expect(frozen.digest, hash);
      final malformed = jsonDecode(frozen.encode()) as Map<String, dynamic>;
      malformed['sha256'] = 'incorrect';
      await expectLater(
        adapter.submit(
          LocalPrintEnvelope(
            'job',
            'a',
            LocalPrintRole.cashier,
            'os-cash',
            jsonEncode(malformed),
            authorizeOutput: () async {},
          ),
        ),
        throwsArgumentError,
      );
      expect(discoverCount, 0);
      expect(calls, isEmpty);
      expect(
        () => LocalPrintDocument.fromPdf(
          title: 'Fake',
          bytes: Uint8List(LocalPrintDocument.maxPdfBytes + 1),
          widthPoints: 226,
          heightPoints: 500,
        ),
        throwsArgumentError,
      );
    },
  );
  test(
    'queue reserves before adapter and missing device remains durable unknown',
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
          destinations: {'os-kitchen'},
        );
        await queue.selectDestination(
          actorId: 1,
          role: LocalPrintRole.kitchen,
          destination: 'os-kitchen',
        );
        await queue.enqueue(
          actorId: 1,
          jobId: 'job',
          role: LocalPrintRole.kitchen,
          payload: document().encode(),
        );
        printers = [];
        await expectLater(
          queue.attempt(
            actorId: 1,
            jobId: 'job',
            attemptId: 'a',
            output: adapter.submit,
          ),
          throwsStateError,
        );
        expect((await queue.review(actorId: 1)).single['status'], 'unknown');
        printers = [const Printer(url: 'os-kitchen')];
        await expectLater(
          queue.attempt(
            actorId: 1,
            jobId: 'job',
            attemptId: 'b',
            output: adapter.submit,
          ),
          throwsStateError,
        );
        expect(calls, isEmpty);
        await queue.attempt(
          actorId: 1,
          jobId: 'job',
          attemptId: 'b',
          priorAttempt: 'a',
          reason: 'Reviewed unavailable-device attempt',
          acknowledgePossibleDuplicate: true,
          output: adapter.submit,
        );
        expect(calls, ['os-kitchen']);
      } finally {
        await db.close();
      }
    },
  );
}
