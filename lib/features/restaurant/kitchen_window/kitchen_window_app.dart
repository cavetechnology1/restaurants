import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:window_manager/window_manager.dart';
import 'kitchen_window_protocol.dart';

/// Separate engine: DTO rendering and narrow IPC only. No persistence/auth/cloud.
Future<void> runKitchenWindow(KitchenWindowArgs args) async {
  await windowManager.ensureInitialized();
  final channel = WindowMethodChannel(
    args.channel,
    mode: ChannelMode.bidirectional,
  );
  final locked = ValueNotifier(false);
  await channel.setMethodCallHandler((call) async {
    if (call.method == 'ping') return 'pong';
    if (call.method == 'lock') {
      locked.value = true;
      return null;
    }
    if (call.method == 'close') {
      locked.value = true;
      // On macOS destroy() terminates the entire process, including the till.
      // Close only this child window; native paired-engine QA checks survival.
      await windowManager.close();
      return null;
    }
    throw StateError('Unsupported main-window command');
  });
  runApp(
    MaterialApp(
      locale: Locale(args.language),
      supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      home: KitchenWindowBoard(
        args: args,
        locked: locked,
        request:
            (method, data) => channel.invokeMethod(method, jsonEncode(data)),
      ),
    ),
  );
  await windowManager.waitUntilReadyToShow(
    WindowOptions(
      size: const Size(1000, 700),
      minimumSize: const Size(480, 400),
      title:
          args.language == 'ar'
              ? 'مطاعم كهف - المطبخ المحلي'
              : 'Cave Restaurants - Local kitchen',
    ),
    () async {
      if (args.bounds != null) await windowManager.setBounds(args.bounds!);
      await windowManager.show();
    },
  );
}

class KitchenWindowBoard extends StatefulWidget {
  const KitchenWindowBoard({
    super.key,
    required this.args,
    required this.locked,
    required this.request,
  });
  final KitchenWindowArgs args;
  final ValueNotifier<bool> locked;
  final Future<dynamic> Function(String, Map<String, Object?>) request;
  @override
  State<KitchenWindowBoard> createState() => _KitchenWindowBoardState();
}

class _KitchenWindowBoardState extends State<KitchenWindowBoard> {
  Timer? _timer;
  List<Map<String, dynamic>> _tickets = [];
  bool _loading = false, _busy = false, _canAdvance = false, _overflow = false;
  String? _error;
  Map<String, Object?>? _pending;
  int _generation = 0;
  String t(String en, String ar) => widget.args.language == 'ar' ? ar : en;
  String statusLabel(String value) => switch (value) {
    'queued' => t('queued', 'بانتظار التحضير'),
    'preparing' => t('preparing', 'قيد التحضير'),
    'ready' => t('ready', 'جاهز'),
    'served' => t('served', 'تم التقديم'),
    'cancelled' => t('cancelled', 'ملغى'),
    _ => value,
  };
  @override
  void initState() {
    super.initState();
    widget.locked.addListener(_lock);
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    unawaited(_refresh());
  }

  void _lock() {
    if (widget.locked.value && mounted) {
      _generation++;
      setState(() {
        _tickets = [];
        _pending = null;
        _error = null;
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.locked.removeListener(_lock);
    _generation++;
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading || _busy || widget.locked.value) return;
    _loading = true;
    final generation = _generation;
    try {
      final r = await widget
          .request('list', {'token': widget.args.token})
          .timeout(const Duration(seconds: 5));
      if (!mounted || generation != _generation || widget.locked.value) return;
      if (r is! Map || r['locked'] == true) {
        widget.locked.value = true;
        return;
      }
      final rows = validateKitchenWindowTickets(r['tickets']);
      setState(() {
        _canAdvance = r['canAdvance'] == true;
        _overflow = r['overflow'] == true;
        _tickets = rows;
        if (_pending == null) _error = null;
      });
    } catch (_) {
      if (mounted && generation == _generation && !widget.locked.value) {
        setState(() {
          _tickets = [];
          _error = t(
            'Disconnected. Refresh to reconnect; no action was assumed.',
            'انقطع الاتصال. حدّث لإعادة الاتصال؛ لم يُفترض تنفيذ أي إجراء.',
          );
        });
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _advance(Map<String, dynamic> ticket, String next) async {
    if (!_canAdvance || _busy || widget.locked.value || _pending != null) {
      return;
    }
    final random = Random.secure();
    _pending = {
      'token': widget.args.token,
      'operation':
          List.generate(
            16,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join(),
      'ticket': ticket['id'],
      'version': ticket['version'],
      'status': next,
    };
    await _retry();
  }

  Future<void> _retry() async {
    final command = _pending;
    if (command == null || _busy || widget.locked.value) return;
    setState(() => _busy = true);
    final generation = ++_generation;
    try {
      final r = await widget
          .request('advance', command)
          .timeout(const Duration(seconds: 5));
      if (!mounted || generation != _generation || widget.locked.value) return;
      if (r is! Map || r['locked'] == true) {
        widget.locked.value = true;
        return;
      }
      if (r['ok'] != true) throw StateError('Unconfirmed result');
      setState(() {
        _pending = null;
        _error = null;
      });
    } catch (_) {
      if (mounted && generation == _generation && !widget.locked.value) {
        setState(
          () =>
              _error = t(
                'Status not confirmed. Retry uses the same operation; do not repeat elsewhere.',
                'لم تتأكد الحالة. إعادة المحاولة تستخدم العملية نفسها؛ لا تكررها في مكان آخر.',
              ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection:
        widget.args.language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
    child: _buildBoard(context),
  );

  Widget _buildBoard(BuildContext context) {
    if (widget.locked.value) {
      return Scaffold(
        body: Center(
          child: Text(
            t(
              'Kitchen locked. Reopen from the signed-in main window.',
              'المطبخ مقفل. أعد فتحه من النافذة الرئيسية بعد تسجيل الدخول.',
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(
          t(
            'Local kitchen · Operating as ${widget.args.staffName}',
            'المطبخ المحلي · المستخدم ${widget.args.staffName}',
          ),
        ),
        actions: [
          IconButton(
            tooltip: t('Refresh', 'تحديث'),
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              t(
                'This window changes kitchen status only. It does not sell, refund, print or change stock.',
                'تغيّر هذه النافذة حالة المطبخ فقط. لا تُجري مبيعات أو استرداداً أو طباعة ولا تغيّر المخزون.',
              ),
            ),
          ),
          if (_overflow)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                t(
                  'More than 200 active tickets. Some are not shown; use the main window to review the queue.',
                  'يوجد أكثر من ٢٠٠ طلب نشط. بعضها غير معروض؛ راجع قائمة الانتظار في النافذة الرئيسية.',
                ),
              ),
            ),
          if (_error != null)
            Padding(padding: const EdgeInsets.all(8), child: Text(_error!)),
          if (_pending != null)
            FilledButton(
              onPressed: _busy ? null : _retry,
              child: Text(
                t(
                  'Retry same status operation',
                  'إعادة محاولة عملية الحالة نفسها',
                ),
              ),
            ),
          Expanded(
            child: ListView(
              children: [
                for (final t in _tickets)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${t['table']} · ${statusLabel(t['status'] as String)}',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          if (t['note'] != '') Text('${t['note']}'),
                          for (final l in t['lines'] as List)
                            Text(
                              '${l['quantity']} × ${l['name']}  ${l['note']}',
                            ),
                          if (_canAdvance &&
                              const {
                                'queued': 'preparing',
                                'preparing': 'ready',
                                'ready': 'served',
                              }.containsKey(t['status']))
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: FilledButton(
                                onPressed:
                                    _busy || _pending != null
                                        ? null
                                        : () => _advance(
                                          t,
                                          const {
                                            'queued': 'preparing',
                                            'preparing': 'ready',
                                            'ready': 'served',
                                          }[t['status']]!,
                                        ),
                                child: Text(
                                  '${widget.args.language == 'ar' ? 'تحديد الحالة:' : 'Mark'} ${statusLabel(const {'queued': 'preparing', 'preparing': 'ready', 'ready': 'served'}[t['status']]!)}',
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
