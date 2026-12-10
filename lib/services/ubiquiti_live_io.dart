import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'device_live.dart';

export 'device_live.dart';

const _timeout = Duration(seconds: 8);

String _host(String raw) {
  var h = raw.trim().replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
  h = h.split('/').first;
  return h;
}

/// جسم multipart/form-data — صيغة نموذج دخول airMAX.
String _multipartBody(String boundary, Map<String, String> fields) {
  final b = StringBuffer();
  fields.forEach((k, v) {
    b.write('--$boundary\r\n');
    b.write('Content-Disposition: form-data; name="$k"\r\n\r\n');
    b.write('$v\r\n');
  });
  b.write('--$boundary--\r\n');
  return b.toString();
}

Future<HttpClientResponse> _get(
  HttpClient c,
  String url, [
  List<Cookie>? cookies,
]) async {
  final req = await c.getUrl(Uri.parse(url));
  if (cookies != null) req.cookies.addAll(cookies);
  return req.close().timeout(_timeout);
}

/// يزيل علامة ترتيب البايت (BOM) بصيغتيها الحقيقية والمشوّهة من بداية نصّ.
String _stripBom(String s) =>
    s.replaceAll('﻿', '').replaceAll('ï»¿', '').trim();

/// يستخرج رمز CSRF (onttoken / x.X_HW_Token) المُضمَّن في صفحة دخول هواوي.
/// بعض الفِرموير (HS8546V) يُضمِّن الرمز في الصفحة لا عبر GetRandCount.asp.
/// يجرّب meta/حقل مخفي باسم onttoken، ثم أيّ متغيّر JS باسم فيه token، ثم أيّ
/// سلسلة سدس-عشرية بطول 32.
String? _extractOnttoken(String html) {
  final patterns = <RegExp>[
    RegExp(
        r'''onttoken['"]?\s*(?:content|value)\s*=\s*['"]([0-9a-fA-F]{16,})['"]''',
        caseSensitive: false),
    RegExp(
        r'''(?:content|value)\s*=\s*['"]([0-9a-fA-F]{16,})['"][^>]*onttoken''',
        caseSensitive: false),
    RegExp(r'''[a-zA-Z_]*[tT]oken[a-zA-Z_]*\s*[:=]\s*['"]([0-9a-fA-F]{16,})['"]'''),
  ];
  for (final p in patterns) {
    final m = p.firstMatch(html);
    if (m != null) return m.group(1);
  }
  // احتياط: أوّل سلسلة سدس-عشرية بطول 32 قرب كلمة token.
  final ti = html.toLowerCase().indexOf('token');
  if (ti >= 0) {
    final window = html.substring(ti, (ti + 400).clamp(0, html.length));
    final m = RegExp(r'[0-9a-fA-F]{32}').firstMatch(window);
    if (m != null) return m.group(0);
  }
  return null;
}

/// مقتطف مُقنَّع من منطقة الرمز في صفحة الدخول، للتشخيص.
String _tokenArea(String html) {
  final i = html.toLowerCase().indexOf('token');
  if (i < 0) return '(لا token)';
  final s = html.substring((i - 20).clamp(0, html.length),
      (i + 90).clamp(0, html.length));
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// اتصال HTTP خام على سوكِت واحد لخوادم هواوي ONT القديمة — يتجاوز تعقيدات
/// HttpClient في dart (Broken pipe / Connection closed / جسم فارغ) بالتحكّم الكامل
/// في السوكِت: keep-alive حقيقي (كل الطلبات على نفس السوكِت)، وقراءة الجسم بـ
/// Content-Length أو ترميز chunked أو حتى إغلاق الخادم.
class _HwConn {
  final Uri uri;
  final String hostHeader;
  final int port;
  final bool tls;
  Socket? _s;
  StreamSubscription<List<int>>? _sub;
  List<int> _buf = [];
  bool _closed = true;
  Completer<void>? _wait;

  _HwConn._(this.uri, this.hostHeader, this.port, this.tls);

  /// يفتح اتصالاً (TLS لـ https) متجاهلاً الشهادة الموقّعة ذاتياً.
  static Future<_HwConn> open(Uri u) async {
    final tls = u.scheme == 'https';
    final port = u.hasPort ? u.port : (tls ? 443 : 80);
    final hostHeader = u.hasPort ? '${u.host}:$port' : u.host;
    final c = _HwConn._(u, hostHeader, port, tls);
    await c._connect();
    return c;
  }

  Future<void> _connect() async {
    // ألغِ اشتراك السوكِت القديم وأغلقه حتى لا تُضاف بايتاته للمخزن الجديد
    // (كان يُفسد سطر حالة الردّ التالي → حالة 0).
    try {
      await _sub?.cancel();
    } catch (_) {}
    try {
      _s?.destroy();
    } catch (_) {}
    _buf = [];
    _wait = null;
    final Socket s = tls
        ? await SecureSocket.connect(uri.host, port,
            onBadCertificate: (_) => true, timeout: _timeout)
        : await Socket.connect(uri.host, port, timeout: _timeout);
    _s = s;
    _closed = false;
    _sub = s.listen(
      (d) {
        _buf.addAll(d);
        _wake();
      },
      onError: (_) {
        _closed = true;
        _wake();
      },
      onDone: () {
        _closed = true;
        _wake();
      },
      cancelOnError: true,
    );
  }

  /// يعيد فتح الاتصال إن أغلقه الخادم (ردّ close-delimited).
  Future<void> _ensureAlive() async {
    if (_closed || _s == null) await _connect();
  }

  void close() {
    try {
      _sub?.cancel();
    } catch (_) {}
    try {
      _s?.destroy();
    } catch (_) {}
    _closed = true;
  }

  void _wake() {
    final w = _wait;
    _wait = null;
    w?.complete();
  }

  Future<void> _more() {
    if (_closed) return Future<void>.value();
    final c = _wait = Completer<void>();
    return c.future.timeout(_timeout, onTimeout: () => _closed = true);
  }

  int _indexOf(List<int> needle, int from) {
    outer:
    for (var i = from; i + needle.length <= _buf.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (_buf[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  /// يرسل طلباً ويقرأ ردّه كاملاً على نفس السوكِت.
  Future<({int status, String body, List<String> setCookie, String framing})>
      send(
    String method,
    String path, {
    String? referer,
    String? reqBody,
    String? cookie,
  }) async {
    await _ensureAlive(); // أعد الاتصال إن أغلقه الخادم بعد الردّ السابق.
    final s = _s!;
    final out = StringBuffer()
      ..write('$method $path HTTP/1.1\r\n')
      ..write('Host: $hostHeader\r\n')
      ..write('User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64)\r\n')
      ..write('Accept: */*\r\n');
    if (referer != null) out.write('Referer: $referer\r\n');
    if (cookie != null && cookie.isNotEmpty) out.write('Cookie: $cookie\r\n');
    final bodyBytes = reqBody == null ? null : utf8.encode(reqBody);
    if (bodyBytes != null) {
      out.write('Content-Type: application/x-www-form-urlencoded\r\n');
      out.write('Content-Length: ${bodyBytes.length}\r\n');
    }
    out.write('Connection: keep-alive\r\n\r\n');
    s.add(latin1.encode(out.toString()));
    if (bodyBytes != null) s.add(bodyBytes);
    await s.flush();

    const crlf2 = [13, 10, 13, 10];
    var he = _indexOf(crlf2, 0);
    while (he < 0 && !_closed) {
      await _more();
      he = _indexOf(crlf2, 0);
    }
    if (he < 0) throw const HttpException('أُغلق الاتصال قبل الترويسة');

    final header = latin1.decode(_buf.sublist(0, he));
    final lines = header.split('\r\n');
    final sp = lines.first.split(' ');
    final status = sp.length > 1 ? (int.tryParse(sp[1]) ?? 0) : 0;
    int? contentLength;
    var chunked = false;
    var connHdr = '';
    final setCookie = <String>[];
    for (var i = 1; i < lines.length; i++) {
      final c = lines[i].indexOf(':');
      if (c < 0) continue;
      final k = lines[i].substring(0, c).trim().toLowerCase();
      final v = lines[i].substring(c + 1).trim();
      if (k == 'content-length') {
        contentLength = int.tryParse(v);
      } else if (k == 'transfer-encoding' &&
          v.toLowerCase().contains('chunked')) {
        chunked = true;
      } else if (k == 'connection') {
        connHdr = v.toLowerCase();
      } else if (k == 'set-cookie') {
        setCookie.add(v);
      }
    }
    final framing =
        'cl=${contentLength ?? '-'}${chunked ? '/chunk' : ''}/$connHdr';

    final bodyStart = he + 4;
    List<int> body;
    if (chunked) {
      body = await _readChunked(bodyStart);
    } else if (contentLength != null) {
      final need = bodyStart + contentLength;
      while (_buf.length < need && !_closed) {
        await _more();
      }
      final end = need < _buf.length ? need : _buf.length;
      body = _buf.sublist(bodyStart, end);
      _buf.removeRange(0, end); // أبقِ البقية للطلب التالي (keep-alive)
    } else {
      // لا طول معلن — اقرأ حتى إغلاق الخادم.
      while (!_closed) {
        await _more();
      }
      body = _buf.sublist(bodyStart);
      _buf.clear();
    }
    return (
      status: status,
      body: utf8.decode(body, allowMalformed: true),
      setCookie: setCookie,
      framing: framing,
    );
  }

  Future<List<int>> _readChunked(int start) async {
    final out = <int>[];
    var pos = start;
    const crlf = [13, 10];
    while (true) {
      var e = _indexOf(crlf, pos);
      while (e < 0 && !_closed) {
        await _more();
        e = _indexOf(crlf, pos);
      }
      if (e < 0) break;
      final sizeHex = latin1.decode(_buf.sublist(pos, e)).split(';').first.trim();
      final size = int.tryParse(sizeHex, radix: 16) ?? 0;
      pos = e + 2;
      if (size == 0) {
        // المقطع الأخير يُتبع بـ trailers اختياريّة ثمّ سطر فارغ \r\n ينهي
        // الرسالة. يجب استهلاكها كاملةً وإلّا بقي \r\n في المخزن يُفسد
        // سطرَ حالة الردّ التالي (keep-alive) فيصبح status=0.
        while (true) {
          var te = _indexOf(crlf, pos);
          while (te < 0 && !_closed) {
            await _more();
            te = _indexOf(crlf, pos);
          }
          if (te < 0) break;
          final trailerLen = te - pos;
          pos = te + 2;
          if (trailerLen == 0) break; // السطر الفارغ = نهاية الرسالة
        }
        break;
      }
      while (_buf.length < pos + size + 2 && !_closed) {
        await _more();
      }
      final end = (pos + size) < _buf.length ? (pos + size) : _buf.length;
      out.addAll(_buf.sublist(pos, end));
      pos = end + 2;
    }
    final cut = pos < _buf.length ? pos : _buf.length;
    _buf.removeRange(0, cut);
    return out;
  }
}

/// نصّ مختصر لاستثناء، للعرض التشخيصي.
String _short(Object e) {
  final s = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length > 150 ? '${s.substring(0, 150)}…' : s;
}

/// يسجّل الدخول لجهاز Ubiquiti/airMAX ويقرأ status.cgi مباشرةً، متجاهلاً شهادة
/// TLS الموقّعة ذاتياً. يجرّب https ثم http. يعمل على أندرويد/سطح المكتب فقط.
Future<DeviceLiveResult> fetchUbiquitiLive({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  for (final scheme in const ['https', 'http']) {
    final client = HttpClient()..connectionTimeout = _timeout;
    client.badCertificateCallback = (cert, hh, p) => true;
    try {
      final base = '$scheme://$h';
      // 1) كوكي الجلسة.
      final r1 = await _get(client, '$base/');
      final cookies = <Cookie>[...r1.cookies];
      await r1.drain<void>();

      // 2) تسجيل الدخول — بصيغة multipart/form-data (نموذج airMAX).
      final boundary = '----netagent${DateTime.now().millisecondsSinceEpoch}';
      final bodyBytes = utf8.encode(
        _multipartBody(boundary, {
          'username': username,
          'password': password,
          'uri': '/',
        }),
      );
      final loginReq = await client.postUrl(Uri.parse('$base/login.cgi'));
      loginReq.cookies.addAll(cookies);
      loginReq.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );
      loginReq.headers.set(HttpHeaders.refererHeader, '$base/');
      loginReq.headers.contentLength = bodyBytes.length;
      loginReq.add(bodyBytes);
      final r2 = await loginReq.close().timeout(_timeout);
      cookies.addAll(r2.cookies);
      await r2.drain<void>();

      // 3) الحالة.
      final r3 = await _get(client, '$base/status.cgi', cookies);
      final body = await r3.transform(utf8.decoder).join();
      dynamic json;
      try {
        json = jsonDecode(body);
      } catch (_) {
        final snippet = body.trim().replaceAll(RegExp(r'\s+'), ' ');
        return DeviceLiveResult(
          online: true,
          error:
              'فشل تسجيل الدخول (رمز ${r3.statusCode}). تأكد من اسم المستخدم وكلمة المرور، '
              'أو أرسل لي محتوى status.cgi. [${snippet.substring(0, snippet.length < 60 ? snippet.length : 60)}]',
        );
      }
      if (json is Map) {
        return DeviceLiveResult(online: true, metrics: parseAirMaxStatus(json));
      }
      return const DeviceLiveResult(online: true, error: 'رد غير متوقع من الجهاز');
    } catch (_) {
      // جرّب البروتوكول التالي.
    } finally {
      client.close(force: true);
    }
  }
  return const DeviceLiveResult(
    online: false,
    error: 'تعذّر الوصول للجهاز. تأكد أنك على شبكة الشركة أو VPN وأن العنوان صحيح.',
  );
}

/// يقرأ تفاصيل MikroTik عبر REST (RouterOS v7، HTTPS، مصادقة Basic)، متجاهلاً
/// الشهادة الموقّعة ذاتياً. يجرّب جدول wireless ثم wifi. يعمل على أندرويد فقط.
Future<DeviceLiveResult> fetchMikrotikLive({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  final auth = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
  var reached = false;
  for (final path in const [
    '/rest/interface/wireless/registration-table',
    '/rest/interface/wifi/registration-table',
  ]) {
    final client = HttpClient()..connectionTimeout = _timeout;
    client.badCertificateCallback = (cert, hh, p) => true;
    try {
      final req = await client.getUrl(Uri.parse('https://$h$path'));
      req.headers.set(HttpHeaders.authorizationHeader, auth);
      final res = await req.close().timeout(_timeout);
      reached = true;
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode == 401) {
        return const DeviceLiveResult(
          online: true,
          error: 'فشل تسجيل الدخول — تحقق من اسم المستخدم وكلمة المرور.',
        );
      }
      if (res.statusCode == 200) {
        dynamic json;
        try {
          json = jsonDecode(body);
        } catch (_) {
          continue;
        }
        final list = json is List ? json : (json is Map ? [json] : const []);
        if (list.isEmpty) continue; // جرّب المسار الآخر.
        return DeviceLiveResult(
          online: true,
          metrics: parseMikrotikRegistration(json),
        );
      }
      // 404 أو غيره → جرّب المسار التالي.
    } catch (_) {
      // جرّب التالي.
    } finally {
      client.close(force: true);
    }
  }
  if (reached) {
    return const DeviceLiveResult(
      online: true,
      error:
          'تعذّر قراءة التفاصيل: فعّل خدمة REST (www-ssl) في RouterOS v7، أو لا يوجد طرف لاسلكي مسجّل.',
    );
  }
  return const DeviceLiveResult(
    online: false,
    error: 'تعذّر الوصول للجهاز. تأكد أنك على شبكة الشركة أو VPN وأن العنوان صحيح.',
  );
}

/// يقرأ تفاصيل Mimosa (C5x/B5/C5c…) عبر POST /login.php (urlencoded) ثم
/// GET /cgi/dashboard.php، متجاهلاً الشهادة الموقّعة ذاتياً. جلسة Mimosa مربوطة
/// بعنوان العميل (بلا كوكي). يجرّب https ثم http. يعمل على أندرويد/سطح المكتب فقط.
Future<DeviceLiveResult> fetchMimosaLive({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  for (final scheme in const ['https', 'http']) {
    final client = HttpClient()..connectionTimeout = _timeout;
    client.badCertificateCallback = (cert, hh, p) => true;
    try {
      final base = '$scheme://$h';
      // 1) تسجيل الدخول — نموذج urlencoded.
      final bodyBytes = utf8.encode(
        'username=${Uri.encodeQueryComponent(username)}'
        '&password=${Uri.encodeQueryComponent(password)}',
      );
      final loginReq = await client.postUrl(Uri.parse('$base/login.php'));
      loginReq.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/x-www-form-urlencoded',
      );
      loginReq.headers.contentLength = bodyBytes.length;
      loginReq.add(bodyBytes);
      final r1 = await loginReq.close().timeout(_timeout);
      final cookies = <Cookie>[...r1.cookies];
      final loginBody = await r1.transform(utf8.decoder).join();
      if (r1.statusCode == 401 ||
          (r1.statusCode == 200 && loginBody.contains('U_LOGIN'))) {
        return const DeviceLiveResult(
          online: true,
          error: 'فشل تسجيل الدخول — تحقق من اسم المستخدم وكلمة المرور.',
        );
      }

      // 2) اللوحة الحيّة.
      final r2 = await _get(client, '$base/cgi/dashboard.php', cookies);
      final body = await r2.transform(utf8.decoder).join();
      dynamic data;
      try {
        data = jsonDecode(body);
      } catch (_) {
        return DeviceLiveResult(
          online: true,
          error: 'تعذّر قراءة لوحة Mimosa (رمز ${r2.statusCode}).',
        );
      }
      if (data is Map) {
        return DeviceLiveResult(
          online: true,
          metrics: parseMimosaDashboard(data),
        );
      }
      return const DeviceLiveResult(online: true, error: 'رد غير متوقع من الجهاز');
    } catch (_) {
      // جرّب البروتوكول التالي.
    } finally {
      client.close(force: true);
    }
  }
  return const DeviceLiveResult(
    online: false,
    error: 'تعذّر الوصول للجهاز. تأكد أنك على شبكة الشركة أو VPN وأن العنوان صحيح.',
  );
}

/// يقرأ القدرة الضوئية والأجهزة من راوتر هواوي فايبر (ONT، HG8145V5/HG8245H) عبر
/// **سوكِت خام** (_HwConn) بدل HttpClient — لتفادي Broken pipe / الجسم الفارغ على
/// هذه الخوادم القديمة. الوصفة مستخرَجة من HAR جلسة ناجحة حقيقية: POST
/// /asp/GetRandCount.asp (التوكن = كامل الجسم بلا BOM) ثم POST /login.cgi
/// بثلاثة حقول فقط (UserName، PassWord base64، x.X_HW_Token) **بلا أيّ ترويسة
/// Cookie وبلا Language**، ثم GET /index.asp لتفعيل الجلسة. الجلسة مرتبطة
/// بالاتصال (keep-alive) لا بكوكي، فلا sid أصلاً؛ تُقرأ الصفحات على نفس الاتصال
/// بمرجع /index.asp. يجرّب https:80 ثم http ثم https:443.
///
/// مهمّ: الجهاز يَقفل مؤقّتاً عند كثرة محاولات الدخول، لذا نُسجّل الدخول مرّة
/// واحدة ونحفظ الاتصال في [_hwSessions] لإعادة استخدامه في التحديثات المتكرّرة.
final Map<String, ({_HwConn conn, String base})> _hwSessions = {};

Future<DeviceLiveResult> fetchHuaweiLive({
  required String host,
  required String username,
  required String password,
}) async {
  final trail = <String>[]; // أثر تشخيصي لكل رابط (يُعرض عند الفشل).
  var reached = false; // اتّصل برابط واحد على الأقل بلا استثناء.

  final pwB64 = base64Encode(utf8.encode(password));
  // المتصفّح الحقيقي يرسل ثلاثة حقول فقط بلا Language (من HAR جلسة ناجحة):
  // UserName & PassWord(base64) & x.X_HW_Token — وبلا أيّ ترويسة Cookie.
  String loginBodyWith(String token) =>
      'UserName=${Uri.encodeQueryComponent(username)}'
      '&PassWord=${Uri.encodeQueryComponent(pwB64)}'
      '&x.X_HW_Token=${Uri.encodeQueryComponent(token)}';

  String head(String s, int n) {
    var t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (password.isNotEmpty) t = t.replaceAll(password, '***');
    if (pwB64.isNotEmpty) t = t.replaceAll(pwB64, '***');
    return t.length > n ? '${t.substring(0, n)}…' : t;
  }

  // تشخيص الدخول (يُملأ في doLogin، للعرض عند الفشل فقط).
  var tokLen = 0;
  var tokStatus = 0;
  var tokHead = '';
  var loginStatus = 0;
  var loginLen = 0;
  var loginMark = '?';
  var idxLen = 0; // طول GET /index.asp بعد الدخول (الكامل=جلسة فعّالة).
  var tokSrc = '?'; // مصدر الرمز: ott (من الصفحة) أو rand (GetRandCount).
  var pgLen = 0; // طول صفحة الدخول.
  var pgTok = ''; // مقتطف منطقة الرمز في صفحة الدخول (تشخيص).

  // يسجّل الدخول مرّة واحدة على الاتصال. الرمز (x.X_HW_Token): يُفضَّل المُضمَّن
  // في صفحة الدخول (onttoken) — وهو الأصحّ لفِرموير HS8546V — وإلّا GetRandCount.
  Future<void> doLogin(_HwConn c, String base) async {
    // 0) صفحة الدخول: استخرج onttoken المُضمَّن.
    String? ottTok;
    try {
      final pg = await c.send('GET', '/', referer: '$base/');
      pgLen = pg.body.length;
      pgTok = _tokenArea(pg.body);
      ottTok = _extractOnttoken(pg.body);
    } catch (_) {}
    // 1) GetRandCount كبديل/للفِرموير الآخر.
    final tok = await c.send('POST', '/asp/GetRandCount.asp',
        referer: '$base/', reqBody: '');
    final randTok = _stripBom(tok.body);
    final token = (ottTok != null && ottTok.length >= 16) ? ottTok : randTok;
    tokSrc = (ottTok != null && ottTok.length >= 16) ? 'ott' : 'rand';
    tokLen = token.length;
    tokStatus = tok.status;
    tokHead = head(token, 42);
    final login = await c.send('POST', '/login.cgi',
        referer: '$base/', reqBody: loginBodyWith(token));
    loginStatus = login.status;
    loginLen = login.body.length;
    loginMark = login.setCookie.any((s) => s.contains('sid=')) ? 'sid' : 'conn';
    try {
      final idx = await c.send('GET', '/index.asp', referer: '$base/login.cgi');
      idxLen = idx.body.length;
    } catch (_) {
      idxLen = -1;
    }
  }

  // يقرأ صفحات البيانات (قدرة/أجهزة/SSID) على اتصال مُسجَّل دخوله مسبقاً — بلا
  // أيّ إعادة دخول. يرجع النتيجة (أو null إن لم توجد بيانات) مع حقول التشخيص.
  Future<
      ({
        DeviceLiveResult? result,
        int opticLen,
        String opticFraming,
        bool hasData,
        int devCount,
        String opticHead,
      })> fetchPages(_HwConn c, String base) async {
    Future<({String body, String framing})> get(String path) async {
      final r = await c.send('GET', path, referer: '$base/index.asp');
      return (body: r.body, framing: r.framing);
    }

    final opticR = await get('/html/amp/opticinfo/opticinfo.asp');
    var m = parseHuaweiOptic(opticR.body);
    final hasData = opticR.body.contains('stOpticInfo');

    var devCount = 0;
    try {
      final clients = parseHuaweiClients(
          (await get('/html/bbsp/common/GetLanUserDevInfo.asp')).body);
      devCount = clients.length;
      if (clients.isNotEmpty) m = m.copyWith(clients: clients);
    } catch (_) {}

    try {
      final ssid =
          parseHuaweiSsid((await get('/html/amp/wlanbasic/WlanBasic.asp')).body);
      if (ssid != null && ssid.isNotEmpty) m = m.copyWith(essid: ssid);
    } catch (_) {}

    return (
      result: m.hasAnyValue ? DeviceLiveResult(online: true, metrics: m) : null,
      opticLen: opticR.body.length,
      opticFraming: opticR.framing,
      hasData: hasData,
      devCount: devCount,
      opticHead: head(opticR.body, 80),
    );
  }

  // 1) جرّب الجلسة المحفوظة أولاً بلا تسجيل دخول — صفر محاولات في الوضع المستقرّ،
  //    تفادياً لقفل مكافحة التخمين في الجهاز عند كثرة المحاولات.
  final cached = _hwSessions[host];
  if (cached != null) {
    try {
      final r = await fetchPages(cached.conn, cached.base);
      if (r.result != null) return r.result!;
    } catch (_) {
      // الاتصال المحفوظ مات — نُسقطه ونُسجّل دخولاً جديداً أدناه.
    }
    cached.conn.close();
    _hwSessions.remove(host);
  }

  // 2) دخول جديد مرّة واحدة لكل عنوان حتى ينجح، ثم احفظ الاتصال لإعادة استخدامه.
  for (final base in huaweiBaseUrls(host)) {
    final uri = Uri.parse(base);
    final tag = base.replaceFirst(RegExp(r'^https?://'), '');
    var step = 'فتح';
    _HwConn? conn;
    try {
      step = 'اتصال';
      conn = await _HwConn.open(uri);
      reached = true;

      step = 'دخول';
      await doLogin(conn, base);

      step = 'قدرة';
      final r = await fetchPages(conn, base);
      if (r.result != null) {
        _hwSessions[host] = (conn: conn, base: base); // احفظ — لا تُغلق الاتصال.
        return r.result!;
      }
      trail.add('[$tag] pg=ط$pgLen src=$tokSrc tok=$tokStatus/$tokLen«$tokHead» '
          'login=$loginStatus(ط$loginLen)→$loginMark idx=ط$idxLen '
          'optic=(ط${r.opticLen}) data=${r.hasData ? 'نعم' : 'لا'} dev=${r.devCount}'
          '\nرمز«$pgTok»\nقدرة«${r.opticHead}»');
      conn.close();
    } catch (e) {
      trail.add('[$tag] فشل عند «$step»: ${_short(e)}');
      conn?.close();
    }
  }
  if (!reached) {
    return const DeviceLiveResult(
      online: false,
      error:
          'تعذّر الوصول للجهاز. تأكد أنك على شبكة الشركة أو VPN وأن العنوان صحيح.',
    );
  }
  return DeviceLiveResult(
    online: true,
    error: 'تعذّر قراءة التفاصيل (تشخيص):\n${trail.join('\n')}',
  );
}

/// فحص اتصال بسيط (TCP) على منافذ الإدارة الشائعة، للأجهزة بلا تفاصيل.
Future<DeviceLiveResult> checkDeviceOnline({
  required String host,
  int? port,
}) async {
  final h = _host(host);
  final ports = <int>[
    if (port != null && port > 0) port,
    443,
    80,
    8291,
    22,
  ];
  for (final p in ports) {
    final sw = Stopwatch()..start();
    try {
      final s = await Socket.connect(h, p, timeout: const Duration(seconds: 4));
      s.destroy();
      return DeviceLiveResult(online: true, latencyMs: sw.elapsedMilliseconds);
    } catch (_) {
      // المنفذ التالي.
    }
  }
  return const DeviceLiveResult(online: false);
}
