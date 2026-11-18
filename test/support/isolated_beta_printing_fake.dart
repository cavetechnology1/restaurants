import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:printing/src/interface.dart';
import 'package:printing/src/method_channel.dart';

/// Actual pinned plugin MethodChannel; never sends traffic to a native printer.
class PrintingNativeCanary {
  static const channel = MethodChannel('net.nfet.printing');
  final methods = <String>[];
  final pdfs = <Uint8List>[];
  final printJobs = <Map<String, dynamic>>[];
  final callbacks = <Future<void>>[];
  final callbackStages = <String>[];
  bool devices = true;
  PrintingPlatform? _previous;
  Future<dynamic> _callback(String method, Map<String, dynamic> args) async {
    callbackStages.add('$method:start');
    final result = Completer<ByteData?>();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, args),
          ),
          result.complete,
        );
    final bytes = await result.future;
    callbackStages.add('$method:response');
    return bytes == null
        ? null
        : const StandardMethodCodec().decodeEnvelope(bytes);
  }

  void install() {
    _previous = PrintingPlatform.instance;
    PrintingPlatform.instance = MethodChannelPrinting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          methods.add(call.method);
          final a = Map<String, dynamic>.from(call.arguments as Map? ?? {});
          if (call.method == 'listPrinters') {
            return devices
                ? [
                  {
                    'url': 'owned://thermal',
                    'name': 'Synthetic thermal',
                    'model': 'thermal',
                    'location': 'owned fixture',
                    'comment': 'not a real device',
                    'default': true,
                    'available': true,
                  },
                ]
                : [];
          }
          if (call.method == 'printingInfo') {
            return {
              'directPrint': true,
              'canPrint': true,
              'canRaster': true,
              'canListPrinters': true,
              'canShare': false,
            };
          }
          if (call.method == 'printPdf') {
            // macOS flutter_tester cannot execute the native FFI document-transfer
            // callback. This canary proves dispatch/completion only, not onLayout
            // or native document transfer. Beta PDF bytes come from rasterPdf.
            printJobs.add(Map.of(a));
            callbacks.add(
              Future<void>(() async {
                await _callback('onCompleted', {
                  'job': a['job'],
                  'completed': true,
                });
              }),
            );
            return 1;
          }
          if (call.method == 'rasterPdf') {
            pdfs.add(a['doc'] as Uint8List);
            callbacks.add(
              Future<void>(() async {
                await _callback('onPageRasterized', {
                  'job': a['job'],
                  'width': 1,
                  'height': 1,
                  'image': Uint8List.fromList([255, 255, 255, 255]),
                });
                await _callback('onPageRasterEnd', {'job': a['job']});
              }),
            );
            return null;
          }
          throw StateError('Unexpected native printing call: ${call.method}');
        });
  }

  Future<void> dispose() async {
    await Future.wait(callbacks);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (_previous != null) PrintingPlatform.instance = _previous!;
  }
}
