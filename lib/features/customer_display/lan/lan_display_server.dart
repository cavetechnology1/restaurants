import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/lan/lan_display_page.dart';
import 'package:cave_restaurants/features/customer_display/lan/qr_svg.dart';

enum LanDisplayStatus { off, starting, listening, error }

/// Shows the customer display on a tablet or phone on the same Wi-Fi.
///
/// A small web server, running only while the shop has the tablet display
/// switched on. The tablet opens its address, types the six-digit code, and
/// then follows the till over a one-way event stream. Nothing here reaches
/// the internet, and nothing is served until the code has been entered.
class LanDisplayServer {
  LanDisplayServer({
    required this.port,
    required this.code,
    required this.status,
    this.bindAddress,
  });

  final int port;
  final String code;
  final ValueNotifier<LanDisplayStatus> status;

  /// For tests: bind to loopback instead of every network.
  final InternetAddress? bindAddress;

  /// How many tablets are connected right now.
  final clients = ValueNotifier<int>(0);

  HttpServer? _server;
  DisplayConfig _config = const DisplayConfig();
  DisplaySnapshot _snapshot = DisplaySnapshot.idle;
  String? error;

  final _sessions = <String>{};
  final _streams = <_Stream>{};

  /// Picture files the page may ask for, by id. Only files the till itself
  /// put in a message are ever served: the page can't name a path.
  final _files = <String, String>{};

  /// Wrong codes per address: [count, first attempt].
  final _attempts = <String, List<Object>>{};

  static const _maxSessions = 8;
  static const _maxImageBytes = 10 * 1024 * 1024;

  int get boundPort => _server?.port ?? port;

  /// The address to type on the tablet (this computer's address on the
  /// network), or null before the server runs or when offline.
  String? get address {
    final ip = _localAddress;
    if (ip == null || _server == null) return null;
    return 'http://$ip:$boundPort/';
  }

  String? _localAddress;

  Future<void> start() async {
    if (_server != null) return;
    status.value = LanDisplayStatus.starting;
    try {
      _localAddress = await localNetworkAddress();
      final server = await HttpServer.bind(
        bindAddress ?? InternetAddress.anyIPv4,
        port,
        shared: false,
      );
      _server = server;
      server.listen(_handle, onError: (_) {});
      error = null;
      status.value = LanDisplayStatus.listening;
    } catch (e) {
      error = '$e';
      status.value = LanDisplayStatus.error;
    }
  }

  Future<void> stop() async {
    for (final s in _streams.toList()) {
      await s.close();
    }
    _streams.clear();
    clients.value = 0;
    _sessions.clear();
    await _server?.close(force: true);
    _server = null;
    status.value = LanDisplayStatus.off;
  }

  void setConfig(DisplayConfig config) {
    if (config == _config) return;
    _config = config;
    _broadcast('config', _configJson());
  }

  void setSnapshot(DisplaySnapshot snapshot) {
    _snapshot = snapshot;
    _broadcast('snapshot', _snapshotJson());
  }

  // ---------------------------------------------------------------- data

  String _fileId(String? path) {
    if (path == null || path.isEmpty) return '';
    final id = sha1.convert(utf8.encode(path)).toString().substring(0, 16);
    _files[id] = path;
    return id;
  }

  String _configJson() {
    final j = _config.toJson();
    j['logo'] = _config.logoPath == null ? null : _fileId(_config.logoPath);
    j['promos'] = [for (final p in _config.promoImages) _fileId(p)];
    final url = _config.shopUrl;
    if (url != null && url.isNotEmpty) {
      try {
        j['shopQrSvg'] = qrSvg(url);
      } catch (_) {}
    }
    return jsonEncode(j);
  }

  String _snapshotJson() {
    final j = _snapshot.toJson();
    j['lines'] = [
      for (final l in _snapshot.lines)
        {...l.toJson(), if (l.imagePath != null) 'image': _fileId(l.imagePath)},
    ];
    if (_snapshot.whishQrBase64 == null && _snapshot.whishQrPath != null) {
      j['whishQr'] = _fileId(_snapshot.whishQrPath);
    }
    final review = _snapshot.reviewUrl;
    if (review != null && review.isNotEmpty) {
      try {
        j['reviewQrSvg'] = qrSvg(review);
      } catch (_) {}
      j.remove('review');
    }
    return jsonEncode(j);
  }

  void _broadcast(String event, String data) {
    for (final s in _streams.toList()) {
      s.send(event, data);
    }
  }

  // -------------------------------------------------------------- server

  String _nonce() {
    final r = Random.secure();
    return base64UrlEncode(List<int>.generate(12, (_) => r.nextInt(256)));
  }

  String? _sessionOf(HttpRequest request) {
    for (final c in request.cookies) {
      if (c.name == 'cave_display' && _sessions.contains(c.value)) {
        return c.value;
      }
    }
    return null;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers
        ..set('Cache-Control', 'no-store')
        ..set('X-Content-Type-Options', 'nosniff')
        ..set('Referrer-Policy', 'no-referrer');
      final path = request.uri.path;
      if (request.method == 'POST' && path == '/pair') {
        await _pair(request);
        return;
      }
      if (request.method != 'GET') {
        await _send(response, 405, 'text/plain', 'Method not allowed');
        return;
      }
      // A QR code can carry the code: /?code=123456 pairs, then drops it.
      if (path == '/' && request.uri.queryParameters.containsKey('code')) {
        final ok = _check(request, request.uri.queryParameters['code'] ?? '');
        if (ok) {
          _issue(response);
          response
            ..statusCode = HttpStatus.seeOther
            ..headers.set(HttpHeaders.locationHeader, '/');
          await response.close();
          return;
        }
      }
      if (path == '/favicon.ico') {
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }
      final session = _sessionOf(request);
      if (path == '/') {
        final nonce = _nonce();
        _csp(response, nonce);
        await _send(
          response,
          200,
          'text/html; charset=utf-8',
          session == null ? lanPairPage(nonce) : lanDisplayPage(nonce),
        );
        return;
      }
      if (session == null) {
        await _send(response, 401, 'text/plain', 'Enter the code first');
        return;
      }
      if (path == '/events') {
        _events(request);
        return;
      }
      if (path.startsWith('/img/')) {
        await _image(response, path.substring(5));
        return;
      }
      await _send(response, 404, 'text/plain', 'Not found');
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  void _csp(HttpResponse response, String nonce) {
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; script-src 'nonce-$nonce'; style-src 'nonce-$nonce'; "
          "img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'self'; "
          "frame-ancestors 'none'",
    );
  }

  Future<void> _send(
    HttpResponse response,
    int status,
    String type,
    String body,
  ) async {
    response
      ..statusCode = status
      ..headers.contentType = ContentType.parse(type)
      ..write(body);
    await response.close();
  }

  bool _check(HttpRequest request, String given) {
    final who = request.connectionInfo?.remoteAddress.address ?? '?';
    final record = _attempts[who];
    final now = DateTime.now();
    if (record != null) {
      final first = record[1] as DateTime;
      if (now.difference(first) > const Duration(minutes: 5)) {
        _attempts.remove(who);
      } else if ((record[0] as int) >= 5) {
        return false;
      }
    }
    // Compared in constant time for what it is worth on a LAN.
    var diff = given.length ^ code.length;
    for (var i = 0; i < min(given.length, code.length); i++) {
      diff |= given.codeUnitAt(i) ^ code.codeUnitAt(i);
    }
    if (diff == 0) {
      _attempts.remove(who);
      return true;
    }
    final r = _attempts.putIfAbsent(who, () => [0, now]);
    r[0] = (r[0] as int) + 1;
    return false;
  }

  void _issue(HttpResponse response) {
    final r = Random.secure();
    final token = base64UrlEncode(
      List<int>.generate(32, (_) => r.nextInt(256)),
    );
    if (_sessions.length >= _maxSessions) _sessions.remove(_sessions.first);
    _sessions.add(token);
    response.cookies.add(
      Cookie('cave_display', token)
        ..httpOnly = true
        ..path = '/'
        ..sameSite = SameSite.strict,
    );
  }

  Future<void> _pair(HttpRequest request) async {
    final response = request.response;
    final body = await utf8.decoder
        .bind(request)
        .join()
        .timeout(const Duration(seconds: 5), onTimeout: () => '');
    final given =
        Uri.splitQueryString(body.length > 64 ? '' : body)['code'] ?? '';
    final nonce = _nonce();
    _csp(response, nonce);
    if (_check(request, given.trim())) {
      _issue(response);
      response
        ..statusCode = HttpStatus.seeOther
        ..headers.set(HttpHeaders.locationHeader, '/');
      await response.close();
      return;
    }
    await _send(
      response,
      403,
      'text/html; charset=utf-8',
      lanPairPage(nonce, error: 'That code is not right.'),
    );
  }

  void _events(HttpRequest request) {
    final response =
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          )
          ..headers.set('Connection', 'keep-alive')
          ..bufferOutput = false;
    final stream = _Stream(response, () {
      _streams.removeWhere((s) => s.response == response);
      clients.value = _streams.length;
    });
    _streams.add(stream);
    clients.value = _streams.length;
    stream.send('config', _configJson());
    stream.send('snapshot', _snapshotJson());
  }

  Future<void> _image(HttpResponse response, String id) async {
    if (id == '_app') {
      final data = await rootBundle.load(
        'assets/images/cave_restaurants_logo.png',
      );
      response
        ..statusCode = 200
        ..headers.contentType = ContentType('image', 'png')
        ..add(data.buffer.asUint8List());
      await response.close();
      return;
    }
    final path = _files[id];
    if (path == null) {
      await _send(response, 404, 'text/plain', 'Not found');
      return;
    }
    final type = _imageType(path);
    final file = File(path);
    if (type == null ||
        !await file.exists() ||
        await file.length() > _maxImageBytes) {
      await _send(response, 404, 'text/plain', 'Not found');
      return;
    }
    response
      ..statusCode = 200
      ..headers.contentType = type;
    await response.addStream(file.openRead());
    await response.close();
  }

  static ContentType? _imageType(String path) {
    final ext = path.toLowerCase().split('.').last;
    return switch (ext) {
      'jpg' || 'jpeg' => ContentType('image', 'jpeg'),
      'png' => ContentType('image', 'png'),
      'webp' => ContentType('image', 'webp'),
      'gif' => ContentType('image', 'gif'),
      _ => null,
    };
  }

  /// This computer's address on the local network (private ranges first).
  static Future<String?> localNetworkAddress() async {
    try {
      final all = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final i in all) {
        for (final a in i.addresses) {
          final ip = a.address;
          final private =
              ip.startsWith('192.168.') ||
              ip.startsWith('10.') ||
              RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip);
          if (private) return ip;
          fallback ??= ip;
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }
}

class _Stream {
  _Stream(this.response, this._onDone) {
    // A short beat: writing to a tablet that has gone is how the server finds
    // out, so the count of connected tablets is right within seconds.
    _keepAlive = Timer.periodic(const Duration(seconds: 3), (_) {
      _write(': keep-alive\n\n');
    });
    response.done.then((_) => close(), onError: (_) => close());
  }

  final HttpResponse response;
  final void Function() _onDone;
  late final Timer _keepAlive;
  bool _closed = false;

  void send(String event, String data) {
    // One line per data row, as the format needs.
    final lines = data.split('\n').map((l) => 'data: $l').join('\n');
    _write('event: $event\n$lines\n\n');
  }

  void _write(String text) {
    if (_closed) return;
    try {
      response.write(text);
    } catch (_) {
      close();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _keepAlive.cancel();
    _onDone();
    try {
      await response.close();
    } catch (_) {}
  }
}
