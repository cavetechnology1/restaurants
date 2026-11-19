import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class _PendingNotice {
  final gate = Completer<void>();
  late Future<void> pending;
  ScaffoldMessengerState? messenger;
  Object? error;
  StackTrace? stack;

  void start(BuildContext context) {
    messenger = ScaffoldMessenger.of(context);
    pending = gate.future
        .then<void>((_) {
          CaveToast.showOn(messenger!, 'Saved once');
        })
        .catchError((Object failure, StackTrace trace) {
          error = failure;
          stack = trace;
        });
  }

  Widget view() => MaterialApp(
    home: Scaffold(
      body: Builder(
        builder:
            (context) => FilledButton(
              onPressed: () => start(context),
              child: const Text('Start operation'),
            ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'captured messenger disposed before async completion safely omits late notice',
    (tester) async {
      final notice = _PendingNotice();
      await tester.pumpWidget(notice.view());
      await tester.tap(find.text('Start operation'));
      expect(notice.messenger!.mounted, isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(notice.messenger!.mounted, isFalse);
      notice.gate.complete();
      await tester.pump();
      await notice.pending;
      expect(
        notice.error,
        isNull,
        reason:
            'A late presentation must not dereference a disposed messenger. ${notice.stack}',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'live captured messenger still presents one notice after async completion',
    (tester) async {
      final notice = _PendingNotice();
      await tester.pumpWidget(notice.view());
      await tester.tap(find.text('Start operation'));
      notice.gate.complete();
      await tester.pump();
      await notice.pending;
      await tester.pumpAndSettle();
      expect(notice.error, isNull);
      expect(find.text('Saved once'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
