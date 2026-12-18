import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/ubiquiti_live_io.dart';

/// صفحة الراوتر الرئيسية على منفذ عشوائي محلي.
Future<HttpServer> _web(void Function(HttpResponse r) reply) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((req) {
    reply(req.response);
    req.response.close();
  });
  return s;
}

/// منفذ مغلق: نفتحه ثم نغلقه فوراً.
Future<int> _closedPort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

void main() {
  test('a redirect to :8443 means Archer', () async {
    final web = await _web((r) {
      r.statusCode = 302;
      r.headers.set('location', 'https://192.168.0.1:8443/');
    });
    addTearDown(() => web.close(force: true));
    expect(await tplinkLooksArcher('127.0.0.1', webPort: web.port, archerPort: await _closedPort()), isTrue);
  });

  test('a page that sends the browser to :8443 by script means Archer', () async {
    final web = await _web((r) {
      r.headers.contentType = ContentType.html;
      r.write('<script>location.href="https://"+location.hostname+":8443/";</script>');
    });
    addTearDown(() => web.close(force: true));
    expect(await tplinkLooksArcher('127.0.0.1', webPort: web.port, archerPort: await _closedPort()), isTrue);
  });

  test('no redirect but the Archer port is open means Archer', () async {
    final web = await _web((r) => r.write('<html>login</html>'));
    final archer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    archer.listen((s) => s.destroy());
    addTearDown(() async {
      await web.close(force: true);
      await archer.close();
    });
    expect(await tplinkLooksArcher('127.0.0.1', webPort: web.port, archerPort: archer.port), isTrue);
  });

  test('a classic page with the Archer port closed is classic', () async {
    final web = await _web((r) => r.write('<html>userRpm/LoginRpm.htm</html>'));
    addTearDown(() => web.close(force: true));
    expect(await tplinkLooksArcher('127.0.0.1', webPort: web.port, archerPort: await _closedPort()), isFalse);
  });
}
