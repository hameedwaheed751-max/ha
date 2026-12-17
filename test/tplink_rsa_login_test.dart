import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:encrypt/encrypt.dart' as aes;
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/ubiquiti_live_io.dart';

// مفتاح RSA تجريبي (512 بت) يحاكي راوتر TL-WR940N/845N بإصدار «كلمة المرور فقط».
final _n = BigInt.parse(
    'daf7b72c05b62cd43cefb48998c33260b19c9f87a33e0f9701befd2fac198357fa3e77b16b913f5597ad9e7b495f3b8839f3d6748db8809c7dc294cca3b8499b',
    radix: 16);
final _d = BigInt.parse(
    '3004cae2988e0edeac4e54e527df069935da071213b6746cc531410cc74d01044e361120c5881b5e28d8c5215bc1af9961a2de584f94118258d8ee0b97f27681',
    radix: 16);
const _seq = 21041;
const _session = 'MABPVYJAPRZKVVGA';

/// يفك التوقيع (كتل hex بطول المفتاح بعد إكمال الأصفار) ويزيل حشو PKCS#1.
String _unsign(String hex) {
  final out = StringBuffer();
  var pos = 0;
  while (pos < hex.length) {
    // كل كتلة مشفّرة ≤ 128 حرفاً؛ المتصفح لا يكمل الأصفار، فنقرأ حتى بداية الكتلة التالية.
    final len = hex.length - pos >= 128 ? 128 : hex.length - pos;
    final m = BigInt.parse(hex.substring(pos, pos + len), radix: 16).modPow(_d, _n);
    final bytes = m.toRadixString(16).padLeft(128, '0');
    final raw = [for (var i = 0; i < bytes.length; i += 2) int.parse(bytes.substring(i, i + 2), radix: 16)];
    final zero = raw.indexOf(0, 2);
    out.write(utf8.decode(raw.sublist(zero + 1)));
    pos += len;
  }
  return out.toString();
}

String _enc(String key, String iv, String plain) =>
    aes.Encrypter(aes.AES(aes.Key.fromUtf8(key), mode: aes.AESMode.cbc))
        .encrypt(plain, iv: aes.IV.fromUtf8(iv))
        .base64;

String _dec(String key, String iv, String b64) =>
    aes.Encrypter(aes.AES(aes.Key.fromUtf8(key), mode: aes.AESMode.cbc))
        .decrypt(aes.Encrypted.fromBase64(b64), iv: aes.IV.fromUtf8(iv));

String _page(String key, String iv, String name, String plain) =>
    '<SCRIPT language="javascript" type="text/javascript" name="encryptedData" data-name="$name">\n'
    'var $name="${_enc(key, iv, plain)}"\n</SCRIPT>\n<HTML>page</HTML>';

/// راوتر وهمي: يتحقق من التوقيع والبيانات كما يفعل الراوتر، ثم يقدّم صفحات مشفّرة.
Future<HttpServer> _router({required String password}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  String? key;
  String? iv;
  server.listen((req) async {
    final body = await utf8.decoder.bind(req).join();
    final r = req.response;
    final path = req.uri.path;
    if (path == '/login/getRsa.json') {
      r.write(jsonEncode({'seq': _seq, 'rsa': {'nn': _n.toRadixString(16), 'mm': '010001'}}));
    } else if (path == '/login/login.json') {
      final j = jsonDecode(body.replaceFirst('JSONDATA: ', '').trim()) as Map<String, dynamic>;
      final sign = Uri.splitQueryString(_unsign(j['sign'] as String));
      final data = j['data'] as String;
      key = sign['key'];
      iv = sign['iv'];
      final hash = crypto.md5.convert(utf8.encode('admin$password')).toString();
      final creds = jsonDecode(_dec(key!, iv!, data)) as Map<String, dynamic>;
      final ok = sign['h'] == hash &&
          sign['s'] == '${_seq + data.length}' &&
          creds['name'] == 'admin' &&
          creds['password'] == password;
      r.write(jsonEncode(ok ? {'valid': true, 'sessionId': _session} : {'valid': false}));
    } else if (req.headers.value('cookie') != 'Authorization=$_seq' || !path.startsWith('/$_session/')) {
      r.statusCode = 401;
    } else if (path.endsWith('/WlanNetworkRpm.htm')) {
      r.write(_page(key!, iv!, 'wlanPara', 'var wlanPara = new Array(0,8,0,"Home-Net",108,101,0,0 );'));
    } else if (path.endsWith('/AssignedIpAddrListRpm.htm')) {
      r.write(_page(key!, iv!, 'DHCPDynList',
          'var DHCPDynList = new Array("TECNO-CAMON","E6-24-0E-DF-A7-BB","192.168.0.100","01:00:00",'
          '"","AA-BB-CC-DD-EE-FF","192.168.0.101","00:30:00", 0,0 );'));
    } else {
      r.write('<HTML>other</HTML>');
    }
    await r.close();
  });
  return server;
}

void main() {
  test('reads the Wi-Fi name and devices from a password-only classic TP-Link', () async {
    final router = await _router(password: 'admin1');
    addTearDown(() => router.close(force: true));
    final r = await fetchTplinkRsaLive(host: '127.0.0.1:${router.port}', password: 'admin1');
    expect(r.error, isNull);
    expect(r.metrics!.essid, 'Home-Net');
    expect(r.metrics!.clients!.map((c) => [c.name, c.ip, c.mac]), [
      ['TECNO-CAMON', '192.168.0.100', 'E6-24-0E-DF-A7-BB'],
      ['192.168.0.101', '192.168.0.101', 'AA-BB-CC-DD-EE-FF'],
    ]);
  });

  test('a wrong password says so', () async {
    final router = await _router(password: 'admin1');
    addTearDown(() => router.close(force: true));
    final r = await fetchTplinkRsaLive(host: '127.0.0.1:${router.port}', password: 'nope');
    expect(r.metrics, isNull);
    expect(r.error, contains('كلمة المرور'));
  });

  test('a router without this login is reported as not this kind', () async {
    final plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    plain.listen((req) async {
      req.response.statusCode = 404;
      await req.response.close();
    });
    addTearDown(() => plain.close(force: true));
    expect(await tplinkHasRsaLogin('127.0.0.1:${plain.port}'), isFalse);
    final router = await _router(password: 'x');
    addTearDown(() => router.close(force: true));
    expect(await tplinkHasRsaLogin('127.0.0.1:${router.port}'), isTrue);
  });
}
