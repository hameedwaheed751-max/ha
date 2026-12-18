import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:encrypt/encrypt.dart' as aes;
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/ubiquiti_live_io.dart';

// مفتاح RSA تجريبي (512 بت) يحاكي TL-WR845N بنظام «cgi_gdpr».
final _n = BigInt.parse(
    'daf7b72c05b62cd43cefb48998c33260b19c9f87a33e0f9701befd2fac198357fa3e77b16b913f5597ad9e7b495f3b8839f3d6748db8809c7dc294cca3b8499b',
    radix: 16);
final _d = BigInt.parse(
    '3004cae2988e0edeac4e54e527df069935da071213b6746cc531410cc74d01044e361120c5881b5e28d8c5215bc1af9961a2de584f94118258d8ee0b97f27681',
    radix: 16);
const _seq = 927114600;

/// يفك توقيع بلا حشو: كتل 128 حرف hex، وكل كتلة 64 بايتاً بأصفار في آخرها.
String _unsign(String hex) {
  final out = BytesBuilder();
  for (var p = 0; p < hex.length; p += 128) {
    final m = BigInt.parse(hex.substring(p, p + 128), radix: 16).modPow(_d, _n);
    final h = m.toRadixString(16).padLeft(128, '0');
    for (var i = 0; i < h.length; i += 2) {
      final b = int.parse(h.substring(i, i + 2), radix: 16);
      if (b != 0) out.addByte(b);
    }
  }
  return utf8.decode(out.toBytes());
}

String _enc(String key, String iv, String plain) =>
    aes.Encrypter(aes.AES(aes.Key.fromUtf8(key), mode: aes.AESMode.cbc)).encrypt(plain, iv: aes.IV.fromUtf8(iv)).base64;

String _dec(String key, String iv, String b64) => aes.Encrypter(aes.AES(aes.Key.fromUtf8(key), mode: aes.AESMode.cbc))
    .decrypt(aes.Encrypted.fromBase64(b64), iv: aes.IV.fromUtf8(iv));

const _reply = '[1,1,0,0,0,0]0\nSSID=Abu shahed\n[1,2,0,0,0,0]0\nSSID=Abu shahed_5G\n'
    '[1,0,0,0,0,0]1\nleaseTimeRemaining=3868\nMACAddress=AA:BB:CC:DD:EE:01\nhostName=Infinix-NOTE-40-Pro\nIPAddress=192.168.0.100\n'
    '[2,0,0,0,0,0]1\nleaseTimeRemaining=5261\nMACAddress=AA:BB:CC:DD:EE:02\nhostName=\nIPAddress=192.168.0.101\n[error]0\n';

/// راوتر وهمي بسلوك الحقيقي: الجلسة مربوطة باتصال الدخول وكوكيه، ولا قراءة قبل فتح «/».
class _Router {
  _Router(this.server, this.password, {this.beacon = 'WPAand11i'});

  final HttpServer server;
  final String password;
  String? key, iv;
  int? loginPort;
  bool homeLoaded = false;
  bool loggedOut = false;
  final reads = <String>[];

  /// وضع الحماية الحالي (Basic = مفتوحة).
  final String beacon;

  static Future<_Router> start(String password, {String beacon = 'WPAand11i'}) async {
    final r = _Router(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), password, beacon: beacon);
    r.server.listen(r._handle);
    return r;
  }

  bool _session(HttpRequest req) =>
      req.headers.value('cookie') == 'JSESSIONID=sess42' && req.connectionInfo?.remotePort == loginPort;

  Future<void> _handle(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    final r = req.response;
    final path = req.uri.toString();
    if (path == '/cgi?8') {
      r.write('[cgi]0\nvar ee="010001";\nvar nn="${_n.toRadixString(16).toUpperCase()}";\nvar seq="$_seq";\n\$.ret=0;\n[error]0\n');
    } else if (req.method == 'GET' && path == '/') {
      if (_session(req)) homeLoaded = true;
      r.write(_session(req) ? '<html>frameset</html>' : '<html>login page</html>');
    } else if (path == '/cgi_gdpr') {
      final sign = RegExp(r'sign=(\w+)').firstMatch(body)!.group(1)!;
      final data = RegExp(r'data=([^\r\n]+)').firstMatch(body)!.group(1)!;
      final s = Uri.splitQueryString(_unsign(sign));
      final hash = crypto.md5.convert(utf8.encode('admin$password')).toString();
      if (s['key'] != null) {
        key = s['key'];
        iv = s['iv'];
        final plain = _dec(key!, iv!, data);
        final ok = s['h'] == hash &&
            s['s'] == '${_seq + data.length}' &&
            plain == '8\r\n[/cgi/login#0,0,0,0,0,0#0,0,0,0,0,0]0,2\r\nusername=admin\r\npassword=$password\r\n';
        if (ok) {
          loginPort = req.connectionInfo?.remotePort;
          r.headers.add('Set-Cookie', 'JSESSIONID=sess42; Path=/; HttpOnly');
        }
        r.write(_enc(key!, iv!, ok ? '[cgi]0\n\$.ret=0;\n[error]0\n' : '[cgi]0\n\$.ret=71233;\n[error]71233\n'));
      } else if (!_session(req) || !homeLoaded || s['h'] != hash || s['s'] != '${_seq + data.length}') {
        r.statusCode = 500;
        r.write('<html><head><title>500 Internal Server Error</title></head></html>');
      } else {
        final plain = _dec(key!, iv!, data);
        reads.add(plain);
        if (plain.contains('/cgi/logout')) {
          loggedOut = true;
          r.write(_enc(key!, iv!, '[error]0'));
        } else if (plain.startsWith('2') || plain.contains('ACT_REBOOT')) {
          r.write(_enc(key!, iv!, '[0,0,0,0,0,0]0\n[error]0\n'));
        } else if (plain.contains('BeaconType')) {
          r.write(_enc(key!, iv!,
              '[1,1,0,0,0,0]0\nSSID=Abu shahed\nBeaconType=$beacon\n[1,2,0,0,0,0]0\nSSID=Abu shahed_5G\nBeaconType=$beacon\n[error]0\n'));
        } else {
          r.write(_enc(key!, iv!, _reply));
        }
      }
    } else {
      r.statusCode = 404;
    }
    await r.close();
  }
}

void main() {
  test('reads the Wi-Fi names and devices from a cgi_gdpr TP-Link over one session connection', () async {
    final router = await _Router.start('pw845');
    addTearDown(() => router.server.close(force: true));
    final r = await fetchTplinkGdprLive(host: '127.0.0.1:${router.server.port}', password: 'pw845');
    expect(r.error, isNull);
    expect(r.metrics!.essid, 'Abu shahed');
    expect(r.metrics!.clients!.map((c) => [c.name, c.ip, c.mac]), [
      ['Infinix-NOTE-40-Pro', '192.168.0.100', 'AA:BB:CC:DD:EE:01'],
      ['192.168.0.101', '192.168.0.101', 'AA:BB:CC:DD:EE:02'],
    ]);
    expect(router.reads.first, startsWith('5&5\r\n[LAN_WLAN#'));
    expect(router.loggedOut, isTrue);
  });

  test('a wrong password says so', () async {
    final router = await _Router.start('pw845');
    addTearDown(() => router.server.close(force: true));
    final r = await fetchTplinkGdprLive(host: '127.0.0.1:${router.server.port}', password: 'nope');
    expect(r.metrics, isNull);
    expect(r.error, contains('كلمة المرور'));
  });

  test('Wi-Fi change renames both bands and sets the password on each', () async {
    final router = await _Router.start('pw845');
    addTearDown(() => router.server.close(force: true));
    final r = await setTplinkWifi(
        host: '127.0.0.1:${router.server.port}', username: '', password: 'pw845', ssid: 'Home', wifiPassword: 'newpass123');
    expect(r.error, isNull);
    expect(r.ok, isTrue);
    expect(
      router.reads.where((p) => p.startsWith('2')).single,
      '2&2\r\n'
      '[LAN_WLAN#1,1,0,0,0,0#0,0,0,0,0,0]0,2\r\nSSID=Home\r\nX_TP_PreSharedKey=newpass123\r\n'
      '[LAN_WLAN#1,2,0,0,0,0#0,0,0,0,0,0]1,2\r\nSSID=Home_5G\r\nX_TP_PreSharedKey=newpass123\r\n',
    );
    expect(router.loggedOut, isTrue);
  });

  test('an open network gets WPA2 when a password is set; name-only change leaves security alone', () async {
    final router = await _Router.start('pw845', beacon: 'Basic');
    addTearDown(() => router.server.close(force: true));
    final host = '127.0.0.1:${router.server.port}';
    expect((await setTplinkWifi(host: host, username: '', password: 'pw845', ssid: 'Abu shahed', wifiPassword: 'newpass123')).ok, isTrue);
    final set = router.reads.where((p) => p.startsWith('2')).single;
    expect(set, contains('BeaconType=11i\r\nIEEE11iAuthenticationMode=PSKAuthentication\r\nIEEE11iEncryptionModes=AESEncryption\r\nX_TP_PreSharedKey=newpass123\r\n'));
    router.reads.clear();
    expect((await setTplinkWifi(host: host, username: '', password: 'pw845', ssid: 'Shop')).ok, isTrue);
    final names = router.reads.where((p) => p.startsWith('2')).single;
    expect(names, isNot(contains('PreSharedKey')));
    expect(names, isNot(contains('BeaconType')));
  });

  test('bad Wi-Fi values are refused before touching the router', () async {
    final router = await _Router.start('pw845');
    addTearDown(() => router.server.close(force: true));
    final host = '127.0.0.1:${router.server.port}';
    expect((await setTplinkWifi(host: host, username: '', password: 'pw845', ssid: 'Home', wifiPassword: 'short')).ok, isFalse);
    expect((await setTplinkWifi(host: host, username: '', password: 'pw845', ssid: 'a\r\nb')).ok, isFalse);
    expect((await setTplinkWifi(host: host, username: '', password: 'pw845', ssid: '')).ok, isFalse);
    expect(router.reads, isEmpty);
  });

  test('reboot sends the reboot operation', () async {
    final router = await _Router.start('pw845');
    addTearDown(() => router.server.close(force: true));
    final r = await rebootTplink(host: '127.0.0.1:${router.server.port}', username: '', password: 'pw845');
    expect(r.error, isNull);
    expect(r.ok, isTrue);
    expect(router.reads.last, '7\r\n[ACT_REBOOT#0,0,0,0,0,0#0,0,0,0,0,0]0,0\r\n');
  });

  test('detects the cgi_gdpr kind and routes fetchTplinkLive to it', () async {
    final router = await _Router.start('pw845');
    addTearDown(() => router.server.close(force: true));
    final host = '127.0.0.1:${router.server.port}';
    expect(await tplinkHasGdprLogin(host), isTrue);
    final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    plain.listen((req) async {
      req.response.statusCode = 404;
      await req.response.close();
    });
    addTearDown(() => plain.close(force: true));
    expect(await tplinkHasGdprLogin('127.0.0.1:${plain.port}'), isFalse);
    final r = await fetchTplinkLive(host: host, username: '', password: 'pw845');
    expect(r.metrics?.essid, 'Abu shahed');
  });
}
