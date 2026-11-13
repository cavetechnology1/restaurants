import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/display_sample.dart';
import 'package:cave_restaurants/features/customer_display/lan/lan_display_server.dart';
import 'package:cave_restaurants/features/customer_display/lan/qr_svg.dart';

/// A tiny HTTP client that keeps cookies.
class Browser {
  Browser(this.base);
  final Uri base;
  final _client = HttpClient()..autoUncompress = false;
  String? cookie;

  Future<({int status, String body, HttpClientResponse response})> get(
    String path, {
    bool follow = false,
  }) async {
    final request = await _client.getUrl(base.resolve(path));
    request.followRedirects = follow;
    if (cookie != null) request.headers.set('cookie', cookie!);
    final response = await request.close();
    _keep(response);
    final body = await utf8.decodeStream(response);
    return (status: response.statusCode, body: body, response: response);
  }

  Future<({int status, String body})> post(String path, String form) async {
    final request = await _client.postUrl(base.resolve(path));
    request.followRedirects = false;
    request.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
    if (cookie != null) request.headers.set('cookie', cookie!);
    request.write(form);
    final response = await request.close();
    _keep(response);
    return (status: response.statusCode, body: await utf8.decodeStream(response));
  }

  void _keep(HttpClientResponse response) {
    for (final c in response.cookies) {
      if (c.name == 'cave_display') cookie = 'cave_display=${c.value}';
    }
  }

  void close() => _client.close(force: true);
}

/// Reads the event stream until [until] appears in it.
Future<String> readUntil(Browser b, String until) async {
  final request = await HttpClient().getUrl(b.base.resolve('/events'));
  request.headers.set('cookie', b.cookie!);
  final response = await request.close();
  final text = StringBuffer();
  final done = Completer<void>();
  final sub = response.transform(utf8.decoder).listen((c) {
    text.write(c);
    if (text.toString().contains(until) && !done.isCompleted) done.complete();
  });
  await done.future.timeout(const Duration(seconds: 5));
  await sub.cancel();
  return text.toString();
}

void main() {
  late LanDisplayServer server;
  late ValueNotifier<LanDisplayStatus> status;
  late Browser browser;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cave_lan_');
    status = ValueNotifier(LanDisplayStatus.off);
    server = LanDisplayServer(
      port: 0,
      code: '123456',
      status: status,
      bindAddress: InternetAddress.loopbackIPv4,
    );
    await server.start();
    browser = Browser(Uri.parse('http://127.0.0.1:${server.boundPort}/'));
  });

  tearDown(() async {
    browser.close();
    await server.stop();
    await temp.delete(recursive: true);
  });

  test('it listens, and stops', () async {
    expect(status.value, LanDisplayStatus.listening);
    await server.stop();
    expect(status.value, LanDisplayStatus.off);
  });

  group('nothing is served before the code', () {
    test('the first page only asks for the code', () async {
      final r = await browser.get('/');
      expect(r.status, 200);
      expect(r.body, contains('name="code"'));
      expect(r.body, isNot(contains('EventSource')));
    });

    test('the event stream and pictures need a session', () async {
      expect((await browser.get('/events')).status, 401);
      expect((await browser.get('/img/abc')).status, 401);
    });

    test('a wrong code is refused, the right one starts a session', () async {
      final bad = await browser.post('/pair', 'code=000000');
      expect(bad.status, 403);
      expect(bad.body, contains('not right'));
      expect(browser.cookie, isNull);

      final good = await browser.post('/pair', 'code=123456');
      expect(good.status, 303);
      expect(browser.cookie, isNotNull);
      final page = await browser.get('/');
      expect(page.status, 200);
      expect(page.body, contains('EventSource'));
    });

    test('the code can ride in the address (a QR code), and is dropped', () async {
      final r = await browser.get('/?code=123456');
      expect(r.status, 303);
      expect(r.response.headers.value('location'), '/');
      expect(browser.cookie, isNotNull);
    });

    test('five wrong codes lock the address out, even for the right one', () async {
      for (var i = 0; i < 5; i++) {
        expect((await browser.post('/pair', 'code=00000$i')).status, 403);
      }
      expect((await browser.post('/pair', 'code=123456')).status, 403);
      expect(browser.cookie, isNull);
    });

    test('other methods and paths are refused', () async {
      await browser.post('/pair', 'code=123456');
      final put = await HttpClient().putUrl(browser.base.resolve('/'));
      final response = await put.close();
      expect(response.statusCode, 405);
      expect((await browser.get('/admin')).status, 404);
      expect((await browser.get('/../../etc/passwd')).status, anyOf(404, 400));
    });
  });

  group('the page', () {
    test('has a nonce policy and no outside requests', () async {
      await browser.post('/pair', 'code=123456');
      final r = await browser.get('/');
      final csp = r.response.headers.value('content-security-policy')!;
      expect(csp, contains("default-src 'none'"));
      expect(csp, contains("script-src 'nonce-"));
      expect(csp, contains("frame-ancestors 'none'"));
      expect(r.response.headers.value('cache-control'), 'no-store');
      // No outside address anywhere in the page.
      expect(RegExp(r'https?://').hasMatch(r.body.replaceAll('http://www.w3.org', '')), isFalse);
      final nonce = RegExp(r"nonce-([A-Za-z0-9_\-=]+)").firstMatch(csp)!.group(1)!;
      expect(r.body, contains('nonce="$nonce"'));
    });
  });

  group('the event stream', () {
    Future<List<String>> read(Browser b, int events) async {
      final request = await HttpClient().getUrl(b.base.resolve('/events'));
      request.headers.set('cookie', b.cookie!);
      final response = await request.close();
      expect(response.headers.contentType?.mimeType, 'text/event-stream');
      final out = <String>[];
      final done = Completer<void>();
      late StreamSubscription sub;
      var buffer = '';
      sub = response.transform(utf8.decoder).listen((chunk) {
        buffer += chunk;
        while (buffer.contains('\n\n')) {
          final i = buffer.indexOf('\n\n');
          out.add(buffer.substring(0, i));
          buffer = buffer.substring(i + 2);
        }
        if (out.length >= events && !done.isCompleted) done.complete();
      });
      await done.future.timeout(const Duration(seconds: 5));
      await sub.cancel();
      return out;
    }

    test('starts with the look and the current screen, then follows the till', () async {
      await browser.post('/pair', 'code=123456');
      server.setConfig(const DisplayConfig(shopName: 'Corner Shop', theme: 'dark'));
      server.setSnapshot(DisplaySample.selling());
      final events = await read(browser, 2);
      expect(events[0], startsWith('event: config'));
      expect(events[1], startsWith('event: snapshot'));
      final snapshot = jsonDecode(events[1].split('data: ').last) as Map;
      expect(snapshot['stage'], 'selling');
      expect((snapshot['lines'] as List).length, 4);
      expect(jsonDecode(events[0].split('data: ').last)['theme'], 'dark');
    });

    test('a tablet gets updates as they happen', () async {
      await browser.post('/pair', 'code=123456');
      final request = await HttpClient().getUrl(browser.base.resolve('/events'));
      request.headers.set('cookie', browser.cookie!);
      final response = await request.close();
      final seen = <String>[];
      final got = Completer<void>();
      final sub = response.transform(utf8.decoder).listen((c) {
        seen.add(c);
        if (seen.join().contains('"stage":"thanks"') && !got.isCompleted) {
          got.complete();
        }
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.clients.value, 1);
      server.setSnapshot(DisplaySample.thanks());
      await got.future.timeout(const Duration(seconds: 5));
      await sub.cancel();
      // The count drops once the server notices the tablet is gone.
      for (var i = 0; i < 100 && server.clients.value != 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(server.clients.value, 0);
    });

    test('a review link goes out as a drawn code, not as a link', () async {
      await browser.post('/pair', 'code=123456');
      server.setSnapshot(DisplaySample.thanks());
      final events = await read(browser, 2);
      final data = events[1].split('data: ').last;
      expect(data, contains('reviewQrSvg'));
      expect(data, isNot(contains('shops.cave.technology/review')));
    });
  });

  group('pictures', () {
    test('only files the till put in a message are served, by an id', () async {
      final photo = File('${temp.path}/cake.jpg')..writeAsBytesSync([1, 2, 3, 4]);
      final secret = File('${temp.path}/secrets.txt')..writeAsStringSync('hunter2');
      await browser.post('/pair', 'code=123456');
      server.setSnapshot(
        DisplaySnapshot(
          stage: DisplayStage.selling,
          lines: [
            DisplayLine(
              name: 'Cake',
              qtyText: '1',
              unitText: '1',
              totalText: '1',
              imagePath: photo.path,
            ),
          ],
          totalText: '1',
        ),
      );
      // The id the page was given.
      final events = await readUntil(browser, '"image"');
      final id = RegExp(r'"image":"([0-9a-f]{16})"').firstMatch(events)!.group(1)!;
      expect(events, isNot(contains(photo.path)));

      final ok = await browser.get('/img/$id');
      expect(ok.status, 200);
      expect(ok.response.headers.contentType?.mimeType, 'image/jpeg');

      // Nothing else is reachable: not a path, not another file, not a guess.
      expect((await browser.get('/img/${Uri.encodeComponent(secret.path)}')).status, 404);
      expect((await browser.get('/img/0000000000000000')).status, 404);
      expect((await browser.get('/img/..%2F..%2Fetc%2Fpasswd')).status, 404);
    });

    test('a file that is not a picture is not served even if registered', () async {
      final txt = File('${temp.path}/notes.txt')..writeAsStringSync('private');
      await browser.post('/pair', 'code=123456');
      server.setConfig(DisplayConfig(promoImages: [txt.path]));
      final text = await readUntil(browser, '"promos"');
      final id = RegExp(r'"promos":\["([0-9a-f]{16})"').firstMatch(text)!.group(1)!;
      expect((await browser.get('/img/$id')).status, 404);
    });
  });

  group('QR codes', () {
    test('are small SVG drawings', () {
      final svg = qrSvg('https://disabled.invalid');
      expect(svg, startsWith('<svg'));
      expect(svg, contains('viewBox'));
      expect(svg.length, lessThan(8000));
      expect(svg, isNot(contains('<script')));
    });
  });

  test('this computer\'s network address looks like one', () async {
    final ip = await LanDisplayServer.localNetworkAddress();
    if (ip != null) expect(ip, matches(RegExp(r'^\d+\.\d+\.\d+\.\d+$')));
  });
}
