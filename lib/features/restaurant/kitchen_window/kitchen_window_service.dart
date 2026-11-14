import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'dart:math';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import '../../../core/models/entities.dart';
import '../../../core/services/local_kitchen_ticket.dart';
import '../../customer_display/customer_display_service.dart';
import 'kitchen_window_protocol.dart';

abstract class KitchenWindowLauncher {
  bool get supported;
  Future<List<MonitorInfo>> monitors();
  Future<void> open({
    required LocalKitchenTicketStore store,
    required UserSession actor,
    required UserSession? Function() currentUser,
    String? monitorId,
    String language = 'en',
  });
  Future<void> close();
}

class KitchenWindowService implements KitchenWindowLauncher {
  @override
  bool get supported =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
  KitchenWindowService._();
  static final instance = KitchenWindowService._();
  WindowMethodChannel? _channel;
  KitchenWindowGateway? _gateway;
  Timer? _watch;
  bool _opening = false;
  @override
  Future<List<MonitorInfo>> monitors() =>
      CustomerDisplayService.instance.monitors();
  @override
  Future<void> open({
    required LocalKitchenTicketStore store,
    required UserSession actor,
    required UserSession? Function() currentUser,
    String? monitorId,
    String language = 'en',
  }) async {
    if (_opening) throw StateError('Kitchen window is opening');
    _opening = true;
    try {
      await close();
      if (!identical(actor, currentUser())) throw StateError('Session changed');
      final displays = await monitors();
      if (!identical(actor, currentUser())) throw StateError('Session changed');
      final target = displays.where((d) => d.id == monitorId).firstOrNull;
      final random = Random.secure();
      final token =
          List.generate(
            32,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
      final args = KitchenWindowArgs(
        token,
        actor.displayName,
        target?.bounds,
        language: language == 'ar' ? 'ar' : 'en',
      );
      late KitchenWindowGateway gateway;
      bool valid() => gateway.valid;
      gateway = KitchenWindowGateway(
        token: token,
        canAdvance: ['owner', 'manager', 'kitchen'].contains(actor.role),
        authorized: () => identical(actor, currentUser()),
        read:
            () async => [
              for (final t in await store.list(
                actorId: actor.id,
                activeOnly: true,
                limit: 201,
                authorize: valid,
              ))
                {
                  'id': t.ticketId,
                  'version': t.statusVersion,
                  'table': t.tableLabel,
                  'note': t.note,
                  'status': t.status,
                  'lines': [
                    for (final l in t.lines)
                      {
                        'name': l.name,
                        'note': l.note,
                        'quantity': l.quantityMicros / 1000000,
                      },
                  ],
                },
            ],
        transition: (op, ticket, version, status) async {
          await store.transition(
            operationId: op,
            actorId: actor.id,
            ticketId: ticket,
            expectedVersion: version,
            status: status,
            reason: 'Explicit same-PC kitchen window action',
            authorize: valid,
          );
        },
      );
      _gateway = gateway;
      // Check actual persisted staff permissions before creating any window.
      await gateway.handle('list', '{"token":"$token"}');
      if (!gateway.valid) throw StateError('Session changed');
      final channel = WindowMethodChannel(
        args.channel,
        mode: ChannelMode.bidirectional,
      );
      _channel = channel;
      await channel.setMethodCallHandler(
        (call) => gateway.handle(call.method, call.arguments),
      );
      await WindowController.create(
        WindowConfiguration(hiddenAtLaunch: true, arguments: args.encode()),
      );
      var ready = false;
      for (var i = 0; i < 20; i++) {
        if (!gateway.valid) throw StateError('Session changed');
        try {
          if (await channel
                  .invokeMethod('ping')
                  .timeout(const Duration(milliseconds: 500)) ==
              'pong') {
            ready = true;
            break;
          }
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      if (!ready) throw StateError('Kitchen window did not become ready');
      _watch = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!gateway.valid) {
          gateway.lock();
          _watch?.cancel();
          unawaited(
            channel
                .invokeMethod('lock')
                .timeout(const Duration(seconds: 2))
                .catchError((_) => null),
          );
        }
      });
    } catch (_) {
      await close();
      rethrow;
    } finally {
      _opening = false;
    }
  }

  @override
  Future<void> close() async {
    _gateway?.lock();
    _gateway = null;
    _watch?.cancel();
    _watch = null;
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      try {
        await channel.invokeMethod('close').timeout(const Duration(seconds: 2));
      } catch (_) {}
      await channel.setMethodCallHandler(null);
    }
  }
}
