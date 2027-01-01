import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:encrypt/encrypt.dart' as aeslib;

import '../models/network_device.dart';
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

/// GET يرجع JSON مُحلَّلاً، أو null عند أي خطأ/رد غير JSON (قراءة أفضل-جهد).
Future<Object?> _getJsonSafe(
  HttpClient c,
  String url,
  List<Cookie>? cookies,
) async {
  try {
    final r = await _get(c, url, cookies);
    if (r.statusCode != 200) {
      await r.drain<void>();
      return null;
    }
    final body = await r.transform(utf8.decoder).join();
    return jsonDecode(body);
  } catch (_) {
    return null;
  }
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
        // قراءات إضافية (أفضل-جهد): المنافذ (iflist)، المتصلون (sta)،
        // وأسماء المضيفين من عقود DHCP (leases.cgi) لدمجها مع المتصلين حسب MAC.
        final iflist = await _getJsonSafe(client, '$base/iflist.cgi', cookies);
        final sta = await _getJsonSafe(client, '$base/sta.cgi', cookies);
        final leases = await _getTextSafe(client, '$base/leases.cgi', cookies);
        return DeviceLiveResult(
          online: true,
          metrics:
              parseAirMaxStatus(json, iflist: iflist, sta: sta, leases: leases),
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

/// جلسة قراءة متتابعة لأنتينا airMAX (وضع التوجيه): دخول مرة واحدة ثم
/// status.cgi فقط كل مرة، ودخول جديد إذا انتهت الجلسة.
class UbntLiveSession {
  UbntLiveSession({
    required this.host,
    required this.username,
    required this.password,
  });

  final String host;
  final String username;
  final String password;

  HttpClient? _client;
  String? _base;
  List<Cookie> _cookies = [];

  Future<Object?> _status() async {
    final r = await _get(_client!, '$_base/status.cgi', _cookies);
    final body = await r.transform(utf8.decoder).join();
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _login() async {
    close();
    final h = _host(host);
    for (final scheme in const ['https', 'http']) {
      final client = HttpClient()..connectionTimeout = _timeout;
      client.badCertificateCallback = (cert, hh, p) => true;
      final base = '$scheme://$h';
      try {
        final r1 = await _get(client, '$base/');
        final cookies = <Cookie>[...r1.cookies];
        await r1.drain<void>();
        final boundary = '----netagent${DateTime.now().millisecondsSinceEpoch}';
        final bodyBytes = utf8.encode(_multipartBody(boundary, {
          'username': username,
          'password': password,
          'uri': '/',
        }));
        final req = await client.postUrl(Uri.parse('$base/login.cgi'));
        req.cookies.addAll(cookies);
        req.headers.set(HttpHeaders.contentTypeHeader,
            'multipart/form-data; boundary=$boundary');
        req.headers.set(HttpHeaders.refererHeader, '$base/');
        req.headers.contentLength = bodyBytes.length;
        req.add(bodyBytes);
        final r2 = await req.close().timeout(_timeout);
        cookies.addAll(r2.cookies);
        await r2.drain<void>();
        _client = client;
        _base = base;
        _cookies = cookies;
        return true;
      } catch (_) {
        client.close(force: true);
      }
    }
    return false;
  }

  /// قراءة واحدة. لا ترمي استثناءً.
  Future<DeviceLiveResult> poll() async {
    try {
      if (_client == null && !await _login()) {
        return const DeviceLiveResult(
          online: false,
          error: 'تعذّر الوصول للجهاز. تأكد أنك على شبكة الشركة أو VPN وأن العنوان صحيح.',
        );
      }
      var json = await _status();
      if (json is! Map) {
        // الجلسة انتهت: دخول جديد مرة واحدة.
        if (!await _login()) {
          return const DeviceLiveResult(online: false, error: 'تعذّر الوصول للجهاز.');
        }
        json = await _status();
      }
      if (json is! Map) {
        return const DeviceLiveResult(
          online: true,
          error: 'فشل تسجيل الدخول. تأكد من اسم المستخدم وكلمة المرور.',
        );
      }
      return DeviceLiveResult(online: true, metrics: parseAirMaxStatus(json));
    } catch (_) {
      close();
      return const DeviceLiveResult(online: false, error: 'انقطع الاتصال بالجهاز.');
    }
  }

  void close() {
    _client?.close(force: true);
    _client = null;
    _base = null;
    _cookies = [];
  }
}

/// GET يرجع نصّ الجسم، أو null عند غير-200/خطأ.
Future<String?> _getTextSafe(
  HttpClient c,
  String url,
  List<Cookie>? cookies,
) async {
  try {
    final r = await _get(c, url, cookies);
    if (r.statusCode != 200) {
      await r.drain<void>();
      return null;
    }
    return await r.transform(utf8.decoder).join();
  } catch (_) {
    return null;
  }
}

/// يستخرج قيمة حقل من صفحة link.cgi: يجرّب `<input name=.. value=..>` (بأي ترتيب)
/// ثم متغيّر JS `var name = "..."`.
String? _airField(String html, String name) {
  // بعض الحقول مكرّرة (chanbw فارغ ثم =20) → نأخذ أول قيمة غير فارغة.
  for (final re in [
    RegExp('name=["\']$name["\'][^>]*value=["\']([^"\']*)["\']'),
    RegExp('value=["\']([^"\']*)["\'][^>]*name=["\']$name["\']'),
  ]) {
    for (final m in re.allMatches(html)) {
      final g = m.group(1);
      if (g != null && g.isNotEmpty) return g;
    }
  }
  final v = RegExp('var\\s+$name\\s*=\\s*"?([^";\n]*)"?').firstMatch(html);
  final g = v?.group(1)?.trim();
  return (g != null && g.isNotEmpty) ? g : null;
}

/// يزيل لاحقة عرض القناة من وضع 802.11 (مثل «11nght20» → «11nght») كما يفعل
/// نموذج airOS عند الإرسال.
String _airBaseMode(String ieee) => ieee.replaceAll(RegExp(r'\d+$'), '');

/// يشتق حقول الأمان لإرسال نموذج airOS من ملف الإعدادات (cfg.cgi).
/// يرجع أزواجاً تُدمج في جسم الإرسال (security + wpa_auth/wpa_key عند الحاجة).
Map<String, String> _airSecurityFields(String cfg) {
  String val(String key) {
    final m = RegExp('(?:^|\\s)${RegExp.escape(key)}=([^\\s]*)').firstMatch(cfg);
    return m?.group(1) ?? '';
  }

  final status = val('aaa.1.status');
  final mode = val('aaa.1.wpa.mode'); // 1=wpa, 2=wpa2
  if (status != 'enabled' || mode.isEmpty) {
    return {'security': 'none'};
  }
  final base = mode == '2' ? 'wpa2' : 'wpa';
  final pairwise = val('aaa.1.wpa.1.pairwise').toUpperCase();
  final cipher = pairwise.contains('CCMP')
      ? 'aes'
      : pairwise.contains('TKIP')
          ? 'tkip'
          : '';
  final mgmt = val('aaa.1.wpa.key.1.mgmt');
  return {
    'security': '$base$cipher',
    'wpa_auth': mgmt.isEmpty ? 'WPA-PSK' : mgmt,
    'wpa_key': val('aaa.1.wpa.psk'),
  };
}

/// يغيّر تردّد/عرض قناة بطاقة لاسلكي Ubiquiti/airOS XM حيّاً: يسجّل الدخول، يقرأ
/// cfg.cgi (الأمان) وlink.cgi (رمز + قيم الحقول)، يُرسل نموذج link.cgi كاملاً
/// (read-modify-write مع تغيير chan_freq فقط) ثم GET /apply.cgi?testmode= للتطبيق.
/// مؤكّد byte-exact من HAR + اختبار حيّ على NanoStation M2. ⚠️ يقطع الوصلة لحظة التطبيق.
/// [changes] يدعم 'frequency' (ميغاهرتز) و'channelWidth' (رقم مثل «20»).
Future<({bool ok, String? error})> setUbiquitiWireless({
  required String host,
  required String username,
  required String password,
  required Map<String, String> changes,
}) async {
  final freq = changes['frequency'];
  if (freq == null || freq.isEmpty) return (ok: false, error: 'لم يُحدَّد التردّد.');
  final width = changes['channelWidth'];
  final h = _host(host);

  for (final scheme in const ['https', 'http']) {
    final client = HttpClient()..connectionTimeout = _timeout;
    client.badCertificateCallback = (_, _, _) => true;
    try {
      final base = '$scheme://$h';
      // 1) جلسة + دخول (نفس نموذج fetchUbiquitiLive).
      final r1 = await _get(client, '$base/');
      final cookies = <Cookie>[...r1.cookies];
      await r1.drain<void>();
      final lb = '----netagent${DateTime.now().millisecondsSinceEpoch}';
      final loginBytes = utf8.encode(_multipartBody(
          lb, {'username': username, 'password': password, 'uri': '/'}));
      final lreq = await client.postUrl(Uri.parse('$base/login.cgi'));
      lreq.cookies.addAll(cookies);
      lreq.headers.set(HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$lb');
      lreq.headers.set(HttpHeaders.refererHeader, '$base/');
      lreq.headers.contentLength = loginBytes.length;
      lreq.add(loginBytes);
      final lres = await lreq.close().timeout(_timeout);
      cookies.addAll(lres.cookies);
      await lres.drain<void>();

      // 2) قراءة الإعدادات (للأمان) وصفحة link.cgi (رمز + قيم).
      final cfg = await _getTextSafe(client, '$base/cfg.cgi', cookies);
      final link = await _getTextSafe(client, '$base/link.cgi', cookies);
      if (cfg == null || link == null) continue; // جرّب البروتوكول التالي
      // حارس أمني: لا تُطبّق إن رجعت الإعدادات ناقصة (الجهاز منشغل/يعيد التشغيل) —
      // وإلا قد يُبنى حقل أمان «none» فيُلغى تشفير الواي‑فاي بالخطأ.
      if (!cfg.contains('aaa.1.status') || !cfg.contains('radio.1.freq')) {
        return (
          ok: false,
          error: 'تعذّرت قراءة إعدادات الجهاز بثبات — قد يكون منشغلاً، أعد المحاولة بعد لحظات.'
        );
      }
      final token = _airField(link, 'token');
      if (token == null || token.isEmpty) {
        return (ok: false, error: 'فشل تسجيل الدخول — تحقق من المستخدم/الكلمة.');
      }

      // 3) بناء مجموعة حقول النموذج (read-modify-write).
      final cw = width ?? _airField(link, 'chanbw') ?? '20';
      final fields = <String, String>{
        'token': token,
        'ackdistance': _airField(link, 'ackdistance') ?? '600',
        'wmode': _airField(link, 'oldwmode') ?? 'ap',
        'oldwmode': _airField(link, 'oldwmode') ?? 'ap',
        'essid': _airField(link, 'essid') ?? '',
        'hidessid': _airField(link, 'hidessid') ?? 'disabled',
        'old_country': _airField(link, 'country') ?? '36',
        'country': _airField(link, 'country') ?? '36',
        'ieee_mode': _airBaseMode(_airField(link, 'ieee_mode') ?? ''),
        'chanbw_select': cw,
        'chanbw': cw,
        'chan_freq': freq,
        'extchannel': '',
        'scan_channels': '',
        'antenna_info': _airField(link, 'antenna_info') ?? '',
        'txpower': _airField(link, 'txpower') ?? '25',
        'rate_module': _airField(link, 'rate_module') ?? 'atheros',
        'rate': _airField(link, 'rate') ?? '15',
        'rate_auto': 'enabled',
        'mcast_rate': _airField(link, 'mcast_rate') ?? '15',
        ..._airSecurityFields(cfg),
      };

      // 4) إرسال النموذج إلى link.cgi.
      final pb = '----WebKitFormBoundary${DateTime.now().millisecondsSinceEpoch}';
      final body = utf8.encode(_multipartBody(pb, fields));
      final preq = await client.postUrl(Uri.parse('$base/link.cgi'));
      preq.cookies.addAll(cookies);
      preq.headers.set(HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$pb');
      preq.headers.set(HttpHeaders.refererHeader, '$base/link.cgi');
      preq.headers.contentLength = body.length;
      preq.add(body);
      final pres = await preq.close().timeout(_timeout);
      await pres.drain<void>();
      if (pres.statusCode != 200) {
        return (ok: false, error: 'فشل الإرسال (رمز ${pres.statusCode}).');
      }

      // 5) تطبيق التغيير (testmode فارغ = دائم).
      final ares = await _get(
          client,
          '$base/apply.cgi?testmode=&_=${DateTime.now().millisecondsSinceEpoch}',
          cookies);
      await ares.drain<void>();
      if (ares.statusCode == 200) return (ok: true, error: null);
      return (ok: false, error: 'فشل التطبيق (رمز ${ares.statusCode}).');
    } catch (_) {
      // جرّب البروتوكول التالي.
    } finally {
      client.close(force: true);
    }
  }
  return (ok: false, error: 'تعذّر الوصول للجهاز.');
}

/// يُعيد تشغيل جهاز Ubiquiti/airOS. البروتوكول مؤكّد byte-exact من صفحة الجهاز
/// (قراءة فقط، 2026-12-13): دخول → GET `reboot.cgi` (يعطي `token` جديداً) →
/// POST `reboot.cgi` multipart بالحقل `token`. ⚠️ يقطع كل المتصلين ~دقيقة.
Future<({bool ok, String? error})> rebootUbiquiti({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  for (final scheme in const ['https', 'http']) {
    final client = HttpClient()..connectionTimeout = _timeout;
    client.badCertificateCallback = (_, _, _) => true;
    try {
      final base = '$scheme://$h';
      // 1) جلسة + دخول (نفس نموذج setUbiquitiWireless).
      final r1 = await _get(client, '$base/');
      final cookies = <Cookie>[...r1.cookies];
      await r1.drain<void>();
      final lb = '----netagent${DateTime.now().millisecondsSinceEpoch}';
      final loginBytes = utf8.encode(_multipartBody(
          lb, {'username': username, 'password': password, 'uri': '/'}));
      final lreq = await client.postUrl(Uri.parse('$base/login.cgi'));
      lreq.cookies.addAll(cookies);
      lreq.headers.set(HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$lb');
      lreq.headers.set(HttpHeaders.refererHeader, '$base/');
      lreq.headers.contentLength = loginBytes.length;
      lreq.add(loginBytes);
      final lres = await lreq.close().timeout(_timeout);
      cookies.addAll(lres.cookies);
      await lres.drain<void>();

      // 2) صفحة تأكيد reboot.cgi → رمز token.
      final page = await _getTextSafe(client, '$base/reboot.cgi', cookies);
      if (page == null) continue; // جرّب البروتوكول التالي
      final token = _airField(page, 'token');
      if (token == null || token.isEmpty) {
        return (ok: false, error: 'فشل تسجيل الدخول — تحقق من المستخدم/الكلمة.');
      }

      // 3) POST reboot.cgi بالرمز → إعادة التشغيل.
      final pb = '----WebKitFormBoundary${DateTime.now().millisecondsSinceEpoch}';
      final body = utf8.encode(_multipartBody(pb, {'token': token}));
      final preq = await client.postUrl(Uri.parse('$base/reboot.cgi'));
      preq.cookies.addAll(cookies);
      preq.headers.set(HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$pb');
      preq.headers.set(HttpHeaders.refererHeader, '$base/reboot.cgi');
      preq.headers.contentLength = body.length;
      preq.add(body);
      final pres = await preq.close().timeout(_timeout);
      await pres.drain<void>();
      if (pres.statusCode == 200) return (ok: true, error: null);
      return (ok: false, error: 'فشل الإرسال (رمز ${pres.statusCode}).');
    } catch (_) {
      // جرّب البروتوكول التالي.
    } finally {
      client.close(force: true);
    }
  }
  return (ok: false, error: 'تعذّر الوصول للجهاز.');
}

// ======================= MikroTik API الثنائي (منفذ 8728) =======================
// بديل تلقائي لأجهزة RouterOS v6 (التي لا تدعم REST). بروتوكول «جُمَل» من «كلمات»
// مُطوّلة الترميز، تنتهي كل جملة بكلمة طول صفر. مؤكّد حيّاً على BaseBox 5 (v6.44).

class _MtApiError implements Exception {
  _MtApiError(this.message, {this.unauthorized = false});
  final String message;
  final bool unauthorized;
}

/// ترميز طول كلمة بصيغة MikroTik API.
List<int> _mtEncLen(int n) {
  if (n < 0x80) return [n];
  if (n < 0x4000) return [(n >> 8) | 0x80, n & 0xff];
  if (n < 0x200000) return [(n >> 16) | 0xC0, (n >> 8) & 0xff, n & 0xff];
  if (n < 0x10000000) {
    return [(n >> 24) | 0xE0, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff];
  }
  return [0xF0, (n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff];
}

List<int> _mtEncWord(String w) {
  final b = utf8.encode(w);
  return [..._mtEncLen(b.length), ...b];
}

List<int> _mtEncSentence(List<String> words) {
  final out = <int>[];
  for (final w in words) {
    out.addAll(_mtEncWord(w));
  }
  out.add(0); // كلمة طول صفر = نهاية الجملة.
  return out;
}

/// عميل API على سوكِت خام، أمر-واحد-في-كل-مرة (كافٍ لقراءتنا التسلسلية).
class _MtApi {
  _MtApi(this._sock) {
    _sub = _sock.listen(_onData, onError: (_) => _failAll('سوكِت'), onDone: () => _failAll('انقطاع'));
  }

  final Socket _sock;
  late final StreamSubscription<Uint8List> _sub;
  final List<int> _in = [];
  Completer<List<Map<String, String>>>? _pending;
  List<Map<String, String>> _rows = [];
  Map<String, String> _done = {};

  static Future<_MtApi> connect(String host, {Duration? timeout}) async {
    final s = await Socket.connect(host, 8728,
        timeout: timeout ?? const Duration(seconds: 8));
    return _MtApi(s);
  }

  void _failAll(String why) {
    final p = _pending;
    _pending = null;
    if (p != null && !p.isCompleted) p.completeError(_MtApiError('تعذّر الاتصال ($why)'));
  }

  void _onData(Uint8List d) {
    _in.addAll(d);
    while (true) {
      final s = _takeSentence();
      if (s == null) break;
      _dispatch(s);
    }
  }

  // يحاول انتزاع جملة كاملة من المخزن؛ يرجع null إن لم تكتمل بعد.
  List<String>? _takeSentence() {
    final words = <String>[];
    var off = 0;
    while (true) {
      final lenInfo = _readLen(off);
      if (lenInfo == null) return null; // طول غير مكتمل.
      final len = lenInfo[0];
      final hdr = lenInfo[1];
      if (len == 0) {
        _in.removeRange(0, off + hdr); // نهاية الجملة.
        return words;
      }
      if (off + hdr + len > _in.length) return null; // محتوى غير مكتمل.
      words.add(utf8.decode(_in.sublist(off + hdr, off + hdr + len), allowMalformed: true));
      off += hdr + len;
    }
  }

  // يقرأ الطول عند [off]؛ يرجع [length, headerBytes] أو null.
  List<int>? _readLen(int off) {
    if (off >= _in.length) return null;
    final c = _in[off];
    if (c & 0x80 == 0) return [c, 1];
    if (c & 0xC0 == 0x80) {
      if (off + 2 > _in.length) return null;
      return [((c & ~0xC0) << 8) | _in[off + 1], 2];
    }
    if (c & 0xE0 == 0xC0) {
      if (off + 3 > _in.length) return null;
      return [((c & ~0xE0) << 16) | (_in[off + 1] << 8) | _in[off + 2], 3];
    }
    if (c & 0xF0 == 0xE0) {
      if (off + 4 > _in.length) return null;
      return [((c & ~0xF0) << 24) | (_in[off + 1] << 16) | (_in[off + 2] << 8) | _in[off + 3], 4];
    }
    if (off + 5 > _in.length) return null;
    return [(_in[off + 1] << 24) | (_in[off + 2] << 16) | (_in[off + 3] << 8) | _in[off + 4], 5];
  }

  void _dispatch(List<String> s) {
    final p = _pending;
    if (p == null || s.isEmpty) return;
    final tag = s.first;
    if (tag == '!re') {
      _rows.add(_attrs(s.sublist(1)));
    } else if (tag == '!done') {
      _done = _attrs(s.sublist(1));
      _pending = null;
      if (!p.isCompleted) p.complete(_rows);
    } else if (tag == '!trap' || tag == '!fatal') {
      final a = _attrs(s.sublist(1));
      _pending = null;
      if (!p.isCompleted) p.completeError(_MtApiError(a['message'] ?? tag));
    }
  }

  Map<String, String> _attrs(List<String> words) {
    final o = <String, String>{};
    for (final w in words) {
      if (w.isEmpty || w[0] != '=') continue;
      final i = w.indexOf('=', 1);
      if (i > 0) {
        o[w.substring(1, i)] = w.substring(i + 1);
      } else {
        o[w.substring(1)] = '';
      }
    }
    return o;
  }

  Future<List<Map<String, String>>> command(List<String> words) {
    if (_pending != null) {
      return Future.error(_MtApiError('أمر قيد التنفيذ'));
    }
    _rows = [];
    _done = {};
    final c = Completer<List<Map<String, String>>>();
    _pending = c;
    _sock.add(_mtEncSentence(words));
    return c.future.timeout(_timeout, onTimeout: () {
      _pending = null;
      throw _MtApiError('انتهت مهلة الأمر');
    });
  }

  Map<String, String> get lastDone => _done;

  Future<void> login(String user, String pass) async {
    final rows = await command(['/login', '=name=$user', '=password=$pass']);
    final ret = lastDone['ret'] ?? (rows.isNotEmpty ? rows.first['ret'] : null);
    if (ret != null && ret.isNotEmpty) {
      // صيغة قديمة (<6.43): md5(0x00 + pass + bin(challenge)).
      final chal = _hexToBytes(ret);
      final digest = crypto.md5
          .convert([0, ...utf8.encode(pass), ...chal])
          .toString();
      try {
        await command(['/login', '=name=$user', '=response=00$digest']);
      } on _MtApiError {
        throw _MtApiError('فشل تسجيل الدخول — تحقق من المستخدم/الكلمة.', unauthorized: true);
      }
    }
  }

  Future<void> close() async {
    await _sub.cancel();
    _sock.destroy();
  }
}

/// ينفّذ أمر API ويرجع قائمة فارغة بدل الرمي عند الفشل (لأوامر اختيارية).
Future<List<Map<String, String>>> _mtSafe(_MtApi api, List<String> words) async {
  try {
    return await api.command(words);
  } on _MtApiError {
    return const [];
  }
}

List<int> _hexToBytes(String hex) {
  final out = <int>[];
  for (var i = 0; i + 1 < hex.length; i += 2) {
    out.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return out;
}

/// يقرأ حالة مايكروتك عبر API الثنائي (v6): نظام + حرارة + منافذ (سرعة حيّة) + ARP.
Future<DeviceLiveResult> _fetchMikrotikApiLive({
  required String host,
  required String username,
  required String password,
}) async {
  _MtApi? api;
  try {
    api = await _MtApi.connect(host, timeout: _timeout);
    try {
      await api.login(username, password);
    } on _MtApiError catch (e) {
      if (e.unauthorized) {
        return const DeviceLiveResult(
          online: true,
          error: 'فشل تسجيل الدخول — تحقق من اسم المستخدم وكلمة المرور.',
        );
      }
      rethrow;
    }

    final resRows = await api.command(['/system/resource/print']);
    final resource = resRows.isNotEmpty ? resRows.first : <String, String>{};
    final healthRows = await _mtSafe(api, ['/system/health/print']);
    final health = healthRows.isNotEmpty ? healthRows.first : const <String, String>{};
    final ifaces = await api.command(['/interface/print']);

    // السرعة الحيّة للمنافذ العاملة (monitor-traffic once لكل منفذ، سقف 8).
    final rates = <String, Object?>{};
    final running = ifaces
        .where((e) => e['running'] == 'true' && e['disabled'] != 'true')
        .map((e) => e['name'] ?? '')
        .where((n) => n.isNotEmpty)
        .take(8)
        .toList();
    for (final name in running) {
      try {
        final mt = await api
            .command(['/interface/monitor-traffic', '=interface=$name', '=once=']);
        if (mt.isNotEmpty) rates[name] = mt.first;
      } on _MtApiError {
        // تجاهل منفذ يتعذّر قياسه.
      }
    }

    final arp = await _mtSafe(api, ['/ip/arp/print']);
    // جدول التسجيل اللاسلكي (لأجهزة البث/السكتر: العملاء المستلِمون هنا لا في ARP).
    final reg = await _mtSafe(api, ['/interface/wireless/registration-table/print']);
    final caps = await _mtSafe(api, ['/caps-man/registration-table/print']);

    // إعدادات اللاسلكي + مراقبة كل بطاقة (noise/ccq/status).
    final wlanCfg = await _mtSafe(api, ['/interface/wireless/print']);
    final wlanMon = <String, Object?>{};
    for (final w in wlanCfg) {
      final name = w['name'] ?? '';
      if (name.isEmpty) continue;
      final mm = await _mtSafe(
          api, ['/interface/wireless/monitor', '=numbers=$name', '=once=']);
      if (mm.isNotEmpty) wlanMon[name] = mm;
    }

    final sys = parseMikrotikSystem(
      resource: resource,
      health: health,
      interfaces: ifaces,
      rates: rates,
      wirelessConfig: wlanCfg,
      wirelessMonitors: wlanMon,
    );
    final clients = mergeClientsByMac(
      [
        ...parseMikrotikRegistrationClients(reg),
        ...parseMikrotikRegistrationClients(caps),
      ],
      parseMikrotikArp(arp),
    );
    final m = NetworkDeviceMetrics(
      router: sys,
      temperatureC: mikrotikTemperature(health),
      clients: clients.isEmpty ? null : clients,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (m.hasAnyValue) return DeviceLiveResult(online: true, metrics: m);
    return const DeviceLiveResult(online: true, error: 'تعذّر قراءة تفاصيل المايكروتك.');
  } on _MtApiError catch (e) {
    return DeviceLiveResult(online: false, error: e.message);
  } catch (e) {
    return DeviceLiveResult(online: false, error: 'تعذّر الاتصال بالمايكروتك (API): ${_short(e)}');
  } finally {
    await api?.close();
  }
}

/// طلب REST واحد لمايكروتك على القاعدة [base] (https/http). يرجع الحالة والجسم،
/// أو status=-1 عند تعذّر الوصول. [body] (JSON) يحوّله إلى POST (أو [method] صريحاً).
Future<({int status, String body})> _mtReq(
  HttpClient c,
  String base,
  String auth,
  String path, {
  String? body,
  String? method,
}) async {
  try {
    final uri = Uri.parse('$base$path');
    final verb = method ?? (body == null ? 'GET' : 'POST');
    final req = await c.openUrl(verb, uri);
    req.headers.set(HttpHeaders.authorizationHeader, auth);
    if (body != null) {
      req.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
      final bytes = utf8.encode(body);
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close().timeout(_timeout);
    final text = await res.transform(utf8.decoder).join();
    return (status: res.statusCode, body: text);
  } catch (_) {
    return (status: -1, body: '');
  }
}

Object? _mtJson(String body) {
  try {
    return jsonDecode(body);
  } catch (_) {
    return null;
  }
}

/// يجد قاعدة REST عاملة: HTTPS (www-ssl) ثم HTTP (www). يرجع null إن تعذّر.
/// يرجع أيضاً رمز 401 عند الوصول بكلمة مرور خاطئة (لتمييزه عن تعذّر الوصول).
Future<({String? base, bool unauthorized})> _mtBase(
  HttpClient c,
  String h,
  String auth,
) async {
  for (final base in ['https://$h', 'http://$h']) {
    final r = await _mtReq(c, base, auth, '/rest/system/resource');
    if (r.status == 401) return (base: null, unauthorized: true);
    if (r.status == 200 && _mtJson(r.body) is Map) {
      return (base: base, unauthorized: false);
    }
  }
  return (base: null, unauthorized: false);
}

/// يقرأ حالة راوتر توزيع MikroTik عبر REST (RouterOS v7، Basic auth): مورد
/// النظام + الحرارة + المنافذ (مع السرعة الحيّة) + جيران ARP (المتصلون).
/// يجرّب HTTPS (www-ssl) ثم HTTP (www). يعمل على أندرويد فقط.
Future<DeviceLiveResult> fetchMikrotikLive({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  final auth = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final found = await _mtBase(client, h, auth);
    if (found.unauthorized) {
      return const DeviceLiveResult(
        online: true,
        error: 'فشل تسجيل الدخول — تحقق من اسم المستخدم وكلمة المرور.',
      );
    }
    final base = found.base;
    if (base == null) {
      // لا REST (غالباً RouterOS v6) → جرّب بروتوكول API الثنائي (منفذ 8728).
      return _fetchMikrotikApiLive(
          host: h, username: username, password: password);
    }

    final resource = _mtJson((await _mtReq(client, base, auth, '/rest/system/resource')).body);
    final health = _mtJson((await _mtReq(client, base, auth, '/rest/system/health')).body);
    final ifaces = _mtJson((await _mtReq(client, base, auth, '/rest/interface')).body);
    final arp = _mtJson((await _mtReq(client, base, auth, '/rest/ip/arp')).body);
    // جدول التسجيل اللاسلكي (أجهزة البث/السكتر): جرّب wireless (قديم) ثم wifi (جديد).
    final reg = _mtJson(
        (await _mtReq(client, base, auth, '/rest/interface/wireless/registration-table')).body);
    final regWifi = _mtJson(
        (await _mtReq(client, base, auth, '/rest/interface/wifi/registration-table')).body);
    // إعدادات اللاسلكي + مراقبة كل بطاقة.
    final wlanCfg = _mtJson(
        (await _mtReq(client, base, auth, '/rest/interface/wireless')).body);
    final wlanMon = <String, Object?>{};
    if (wlanCfg is List) {
      await Future.wait(wlanCfg.whereType<Map>().map((w) async {
        final name = '${w['name'] ?? ''}';
        if (name.isEmpty) return;
        final r = await _mtReq(client, base, auth, '/rest/interface/wireless/monitor',
            body: jsonEncode({'numbers': name, 'once': true}));
        if (r.status == 200) wlanMon[name] = _mtJson(r.body);
      }));
    }

    // السرعة الحيّة للمنافذ العاملة فقط (POST monitor-traffic once لكل منفذ).
    final rates = <String, Object?>{};
    if (ifaces is List) {
      final running = ifaces
          .whereType<Map>()
          .where((e) => '${e['running']}' == 'true' && '${e['disabled']}' != 'true')
          .map((e) => '${e['name']}')
          .where((n) => n.isNotEmpty)
          .take(8) // سقف أمان لعدد النداءات.
          .toList();
      await Future.wait(running.map((name) async {
        final r = await _mtReq(client, base, auth, '/rest/interface/monitor-traffic',
            body: jsonEncode({'interface': name, 'once': true}));
        if (r.status == 200) rates[name] = _mtJson(r.body);
      }));
    }

    final sys = parseMikrotikSystem(
      resource: resource,
      health: health,
      interfaces: ifaces,
      rates: rates,
      wirelessConfig: wlanCfg,
      wirelessMonitors: wlanMon,
    );
    final clients = mergeClientsByMac(
      [
        ...parseMikrotikRegistrationClients(reg),
        ...parseMikrotikRegistrationClients(regWifi),
      ],
      parseMikrotikArp(arp),
    );
    final m = NetworkDeviceMetrics(
      router: sys,
      temperatureC: mikrotikTemperature(health),
      clients: clients.isEmpty ? null : clients,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (m.hasAnyValue) return DeviceLiveResult(online: true, metrics: m);
    return const DeviceLiveResult(
      online: true,
      error: 'تعذّر قراءة تفاصيل المايكروتك عبر REST.',
    );
  } finally {
    client.close(force: true);
  }
}

/// يغيّر إعدادات بطاقة لاسلكي في MikroTik. [changes] خريطة بأسماء حقول RouterOS
/// (frequency / band / channel-width / ssid / radio-name / rate-set /
/// supported-rates-a/g / basic-rates-a/g / tx-power-mode / tx-power).
/// ⚠️ تغيير التردّد/الباند/الريت يقطع المتصلين. REST (v7) عبر PATCH، وإلا API (v6).
Future<({bool ok, String? error})> setMikrotikWireless({
  required String host,
  required String username,
  required String password,
  String interfaceId = '',
  String interfaceName = '',
  required Map<String, String> changes,
}) async {
  if (changes.isEmpty) return (ok: false, error: 'لا توجد تغييرات.');
  final h = _host(host);
  final auth = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  // أولاً REST (v7).
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final found = await _mtBase(client, h, auth);
    if (found.unauthorized) {
      return (ok: false, error: 'فشل تسجيل الدخول — تحقق من المستخدم/الكلمة.');
    }
    final base = found.base;
    if (base != null) {
      if (interfaceId.isEmpty) {
        return (ok: false, error: 'تعذّر تحديد بطاقة اللاسلكي (معرّف مفقود).');
      }
      final id = interfaceId.startsWith('*') ? interfaceId : '*$interfaceId';
      final r = await _mtReq(client, base, auth, '/rest/interface/wireless/$id',
          method: 'PATCH', body: jsonEncode(changes));
      if (r.status == 200 || r.status == 201) return (ok: true, error: null);
      return (ok: false, error: 'فشل التغيير عبر REST (رمز ${r.status}).');
    }
  } finally {
    client.close(force: true);
  }

  // وإلا API الثنائي (v6).
  _MtApi? api;
  try {
    api = await _MtApi.connect(h, timeout: _timeout);
    try {
      await api.login(username, password);
    } on _MtApiError catch (e) {
      return (ok: false, error: e.unauthorized ? 'فشل تسجيل الدخول — تحقق من المستخدم/الكلمة.' : e.message);
    }
    final words = <String>[
      '/interface/wireless/set',
      interfaceId.isNotEmpty ? '=.id=$interfaceId' : '=numbers=$interfaceName',
    ];
    changes.forEach((k, v) => words.add('=$k=$v'));
    await api.command(words);
    return (ok: true, error: null);
  } on _MtApiError catch (e) {
    return (ok: false, error: e.message);
  } catch (e) {
    return (ok: false, error: 'تعذّر التغيير (API): ${_short(e)}');
  } finally {
    await api?.close();
  }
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

/// يقرأ القدرة الضوئية والأجهزة من راوتر هواوي فايبر (ONT، HS8546V/HG8145V5) عبر
/// **سوكِت خام** (_HwConn) بدل HttpClient — لتفادي Broken pipe / الجسم الفارغ على
/// هذه الخوادم القديمة. الوصفة مستخرَجة من JS صفحة الدخول ومؤكّدة ضدّ الجهاز:
///   GET / → الرمز المُضمَّن cnt من  GetRandCnt(){ return '…'; }
///   POST /login.cgi  بكوكي  Cookie=body:Language:english:id=-1  وحقول
///     UserName & PassWord(base64) & x.X_HW_Token=cnt
///   النجاح يُرجِع  Set-Cookie: Cookie=sid=…:id=1  — يُستعمل كوكي sid لكلّ طلب
///   تالٍ (الجلسة مرتبطة بالكوكي، تعمل على أيّ اتصال). يجرّب https:80 ثم http ثم
///   https:443.
///
/// مهمّ: الجهاز يَقفل مؤقّتاً عند كثرة محاولات الدخول، لذا نُسجّل الدخول مرّة
/// واحدة ونحفظ كوكي الجلسة (sid) في [_hwSessions] لإعادة استخدامه في التحديثات
/// المتكرّرة بلا إعادة دخول. الجلسة مرتبطة بالكوكي فتعمل على أيّ اتصال.
final Map<String, ({String sid, String base})> _hwSessions = {};

/// قراءة جهاز Tenda (خادم GoAhead، فِرموير V12+). مؤكّد حيّاً 2026-12-13 على
/// راوتر Tenda PPPoE. يُستعمل السوكِت الخام [_HwConn] لأن ردّ GoAhead
/// (HTTP/1.0، بلا Content-Length على بعض الردود) يُفشل HttpClient في dart
/// («Connection closed before full header»). الوصفة (مستخرَجة من JS الجهاز):
///   POST /login/Auth  جسم  password=base64(الكلمة)  → Set-Cookie: ecos_pw=…
///   GET /goform/getHomePageInfo?modules=systemInfo,wifiBasicCfg,wifiEn,lanCfg,onlineList
///     بكوكي ecos_pw → JSON. اسم المستخدم يُتجاهَل (Tenda بكلمة مرور فقط).
Future<DeviceLiveResult> fetchTendaLive({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  _HwConn? conn;
  try {
    conn = await _HwConn.open(Uri.parse('http://$h'));
    final base = 'http://$h';
    // 1) دخول: password=base64(الكلمة) (urlencoded).
    final pwB64 = base64Encode(utf8.encode(password));
    final loginBody = 'password=${Uri.encodeQueryComponent(pwB64)}';
    final lr = await conn.send('POST', '/login/Auth',
        referer: '$base/login.html', reqBody: loginBody);
    // استخرج كوكي الجلسة ecos_pw من Set-Cookie.
    String? cookie;
    for (final sc in lr.setCookie) {
      final first = sc.split(';').first.trim();
      if (first.toLowerCase().startsWith('ecos_pw=')) cookie = first;
    }
    if (cookie == null) {
      return const DeviceLiveResult(
        online: true,
        error: 'فشل تسجيل الدخول — تحقّق من كلمة مرور الجهاز.',
      );
    }
    // 2) قراءة الصفحة الرئيسية (وحدات متعددة في طلب واحد).
    const modules =
        'systemInfo,wifiBasicCfg,wifiEn,lanCfg,onlineList';
    final dr = await conn.send('GET',
        '/goform/getHomePageInfo?modules=$modules',
        referer: '$base/index.html', cookie: cookie);
    if (dr.status != 200 || dr.body.trim().isEmpty) {
      return DeviceLiveResult(
          online: true, error: 'رد غير متوقع من الجهاز (${dr.status}).');
    }
    final json = jsonDecode(dr.body);
    if (json is! Map) {
      return const DeviceLiveResult(
          online: true, error: 'رد غير متوقع من الجهاز.');
    }
    return DeviceLiveResult(online: true, metrics: parseTendaHome(json));
  } catch (e) {
    return DeviceLiveResult(online: false, error: 'تعذّر الوصول للجهاز: ${_short(e)}');
  } finally {
    conn?.close();
  }
}

Future<DeviceLiveResult> fetchHuaweiLive({
  required String host,
  required String username,
  required String password,
}) async {
  final trail = <String>[]; // أثر تشخيصي لكل رابط (يُعرض عند الفشل).
  var reached = false; // اتّصل برابط واحد على الأقل بلا استثناء.

  final pwB64 = base64Encode(utf8.encode(password));
  // ثلاثة حقول (من JS صفحة الدخول): UserName & PassWord(base64) & x.X_HW_Token.
  // الكوكي Cookie=body:Language:english:id=-1 يُرسَل عبر وسيط cookie في send.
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

  // تشخيص (يُملأ أثناء المحاولة، للعرض عند الفشل فقط).
  var pgLen = 0; // طول صفحة الدخول.
  var cntLen = 0; // طول الرمز المُضمَّن cnt.
  var loginStatus = 0;
  var loginLen = 0;
  var sidMark = 'لا'; // هل حصلنا على كوكي الجلسة sid؟
  var lastPage = ''; // صفحة الدخول الأخيرة (لمعرفة رفض كلمة المرور).

  // يسجّل الدخول بالوصفة الدقيقة المستخرَجة من JS صفحة الجهاز (HS8546V) والمؤكّدة
  // ضدّ الجهاز الفعلي:
  //   GET / → استخراج الرمز المُضمَّن cnt من  GetRandCnt(){ return '…'; }
  //   POST /login.cgi  بكوكي  Cookie=body:Language:english:id=-1  وحقول
  //     UserName & PassWord(base64) & x.X_HW_Token=cnt
  //   النجاح يُرجِع  Set-Cookie: Cookie=sid=…:id=1  — يُستعمل كوكي sid لكلّ
  //   الطلبات التالية (الجلسة مرتبطة بالكوكي، تعمل على أيّ اتصال).
  // يرجع كوكي الجلسة (sid) أو null عند فشل الدخول.
  Future<String?> doLogin(_HwConn c, String base) async {
    final pg = await c.send('GET', '/', referer: '$base/');
    pgLen = pg.body.length;
    lastPage = pg.body;
    final m = huaweiCntPattern.firstMatch(pg.body);
    final cnt = m?.group(1) ?? '';
    cntLen = cnt.length;
    const initCookie = 'Cookie=body:Language:english:id=-1';
    final login = await c.send('POST', '/login.cgi',
        referer: '$base/', reqBody: loginBodyWith(cnt), cookie: initCookie);
    loginStatus = login.status;
    loginLen = login.body.length;
    String? sid;
    for (final sc in login.setCookie) {
      if (sc.contains('sid=')) {
        sid = sc.split(';').first.trim(); // Cookie=sid=…:Language:english:id=1
        break;
      }
    }
    sidMark = sid != null ? 'نعم' : 'لا';
    return sid;
  }

  // يقرأ صفحات البيانات (قدرة/أجهزة/SSID) بكوكي الجلسة sid على اتصال خاصّ بها
  // (اتصال الدخول يموت بعد login.cgi، لكن الجلسة مرتبطة بالكوكي فتعمل على أيّ
  // اتصال). يعيد فتح الاتصال مرّة عند فشل/فراغ أيّ طلب. يرجع النتيجة مع التشخيص.
  Future<
      ({
        DeviceLiveResult? result,
        int opticLen,
        bool hasData,
        int devCount,
        String opticHead,
      })> fetchPages(String base, String sid) async {
    final uri = Uri.parse(base);
    var conn = await _HwConn.open(uri);
    Future<String> get(String path) async {
      try {
        final r =
            await conn.send('GET', path, referer: '$base/index.asp', cookie: sid);
        if (r.body.isNotEmpty) return r.body;
      } catch (_) {
        // أعِد الاتصال أدناه.
      }
      conn.close();
      conn = await _HwConn.open(uri);
      final r2 =
          await conn.send('GET', path, referer: '$base/index.asp', cookie: sid);
      return r2.body;
    }

    try {
      final opticBody = await get('/html/amp/opticinfo/opticinfo.asp');
      var m = parseHuaweiOptic(opticBody);
      final hasData = opticBody.contains('stOpticInfo');

      var devCount = 0;
      try {
        final clients = parseHuaweiClients(
            await get('/html/bbsp/common/GetLanUserDevInfo.asp'));
        devCount = clients.length;
        if (clients.isNotEmpty) m = m.copyWith(clients: clients);
      } catch (_) {}

      try {
        final ssid =
            parseHuaweiSsid(await get('/html/amp/wlanbasic/WlanBasic.asp'));
        if (ssid != null && ssid.isNotEmpty) m = m.copyWith(essid: ssid);
      } catch (_) {}

      return (
        result:
            m.hasAnyValue ? DeviceLiveResult(online: true, metrics: m) : null,
        opticLen: opticBody.length,
        hasData: hasData,
        devCount: devCount,
        opticHead: head(opticBody, 80),
      );
    } finally {
      conn.close();
    }
  }

  // 1) جلسة محفوظة (كوكي sid): جرّبها بلا تسجيل دخول — صفر محاولات دخول في الوضع
  //    المستقرّ، تفادياً لقفل مكافحة التخمين في الجهاز.
  final cached = _hwSessions[host];
  if (cached != null) {
    try {
      final r = await fetchPages(cached.base, cached.sid);
      if (r.result != null) return r.result!;
    } catch (_) {
      // الكوكي المحفوظ انتهى — نُسقطه ونُسجّل دخولاً جديداً أدناه.
    }
    _hwSessions.remove(host);
  }

  // 2) دخول جديد مرّة واحدة لكل عنوان حتى ينجح، ثم احفظ كوكي الجلسة.
  for (final base in huaweiBaseUrls(host)) {
    final uri = Uri.parse(base);
    final tag = base.replaceFirst(RegExp(r'^https?://'), '');
    var step = 'فتح';
    _HwConn? loginConn;
    try {
      step = 'اتصال';
      loginConn = await _HwConn.open(uri);
      reached = true;

      step = 'دخول';
      final sid = await doLogin(loginConn, base);
      loginConn.close(); // اتصال الدخول يموت بعد login.cgi على أيّ حال.
      if (sid == null) {
        trail.add('[$tag] pg=ط$pgLen cnt=$cntLen '
            'login=$loginStatus(ط$loginLen) sid=$sidMark — فشل الدخول');
        // الراوتر رفض كلمة المرور: لا نجرّب بقية الروابط (قفل التخمين).
        if (huaweiPasswordRejected(
            loginPage: lastPage, loginStatus: loginStatus, gotSid: false)) {
          break;
        }
        continue;
      }

      step = 'قدرة';
      final r = await fetchPages(base, sid);
      if (r.result != null) {
        _hwSessions[host] = (sid: sid, base: base); // احفظ كوكي الجلسة.
        return r.result!;
      }
      trail.add('[$tag] pg=ط$pgLen cnt=$cntLen '
          'login=$loginStatus(ط$loginLen) sid=$sidMark '
          'optic=(ط${r.opticLen}) data=${r.hasData ? 'نعم' : 'لا'} dev=${r.devCount}'
          '\nقدرة«${r.opticHead}»');
    } catch (e) {
      trail.add('[$tag] فشل عند «$step»: ${_short(e)}');
      loginConn?.close();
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

/// يفكّ ترميز \xNN في نصوص صفحات هواوي (مثل 15\x2d5G → 15-5G).
String _hwUnescape(String? s) => (s ?? '').replaceAllMapped(
    RegExp(r'\\x([0-9a-fA-F]{2})'),
    (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)));

/// يسجّل الدخول لراوتر هواوي ويرجع (كوكي الجلسة sid، الرابط الأساس) أو null.
/// الوصفة نفسها المؤكّدة في [fetchHuaweiLive].
Future<({String sid, String base})?> _huaweiLogin(
    String host, String username, String password) async {
  final pwB64 = base64Encode(utf8.encode(password));
  for (final base in huaweiBaseUrls(host)) {
    final uri = Uri.parse(base);
    _HwConn? c;
    try {
      c = await _HwConn.open(uri);
      final pg = await c.send('GET', '/', referer: '$base/');
      final cnt = huaweiCntPattern.firstMatch(pg.body)?.group(1) ?? '';
      final login = await c.send('POST', '/login.cgi',
          referer: '$base/',
          reqBody: 'UserName=${Uri.encodeQueryComponent(username)}'
              '&PassWord=${Uri.encodeQueryComponent(pwB64)}'
              '&x.X_HW_Token=${Uri.encodeQueryComponent(cnt)}',
          cookie: 'Cookie=body:Language:english:id=-1');
      c.close();
      for (final sc in login.setCookie) {
        if (sc.contains('sid=')) {
          return (sid: sc.split(';').first.trim(), base: base);
        }
      }
      // الراوتر رفض كلمة المرور: لا نجرّب بقية الروابط (قفل التخمين).
      if (huaweiPasswordRejected(
          loginPage: pg.body, loginStatus: login.status, gotSid: false)) {
        return null;
      }
    } catch (_) {
      c?.close();
    }
  }
  return null;
}

/// يقرأ من صفحة WlanBasic: رمز onttoken (لـ set.cgi) وSSID النطاقين الحاليين.
Future<({String token, String ssid24, String ssid5})?> _huaweiReadWlan(
    String base, String sid) async {
  final uri = Uri.parse(base);
  _HwConn? c;
  try {
    c = await _HwConn.open(uri);
    final r = await c.send('GET', '/html/amp/wlanbasic/WlanBasic.asp',
        referer: '$base/index.asp', cookie: sid);
    c.close();
    final tok = RegExp(r'name="onttoken"[^>]*value="([0-9a-fA-F]+)"')
        .firstMatch(r.body)
        ?.group(1);
    if (tok == null) return null;
    final s24 = _hwUnescape(
        RegExp(r'WLANConfiguration\\x2e1","ath0","1","([^"]*)"')
            .firstMatch(r.body)
            ?.group(1));
    final s5 = _hwUnescape(
        RegExp(r'WLANConfiguration\\x2e5","ath4","1","([^"]*)"')
            .firstMatch(r.body)
            ?.group(1));
    return (token: tok, ssid24: s24, ssid5: s5);
  } catch (_) {
    c?.close();
    return null;
  }
}

/// يطبّق SSID (وكلمة مرور اختيارية) على نطاق واحد عبر set.cgi (غلاف WifiCover).
/// [domain] مسار WLANConfiguration، [standard] 11bgn لـ2.4G أو 11ac لـ5G.
Future<bool> _huaweiSetBand({
  required String base,
  required String sid,
  required String domain,
  required String standard,
  required String ssid,
  String? wifiPassword,
  required String token,
}) async {
  final uri = Uri.parse(base);
  String e(String s) => Uri.encodeQueryComponent(s);
  var body = 'y.Enable=1&y.SSIDAdvertisementEnabled=1&y.SSID=${e(ssid)}'
      '&y.X_HW_AssociateNum=32&y.BeaconType=WPAand11i'
      '&y.X_HW_WPAand11iAuthenticationMode=PSKAuthentication'
      '&y.X_HW_WPAand11iEncryptionModes=TKIPandAESEncryption'
      '&y.X_HW_GroupRekey=3600&z.Enable=0&z.X_HW_ConfigMethod=PushButton'
      '&w.SsidInst=1&w.SSID=${e(ssid)}&w.Enable=1&w.Standard=$standard'
      '&w.BasicAuthenticationMode=None&w.BasicEncryptionModes=TKIPandAESEncryption'
      '&w.WPAAuthenticationMode=EAPAuthentication'
      '&w.WPAEncryptionModes=TKIPandAESEncryption'
      '&w.IEEE11iAuthenticationMode=EAPAuthentication'
      '&w.IEEE11iEncryptionModes=TKIPandAESEncryption'
      '&w.MixAuthenticationMode=PSKAuthentication'
      '&w.MixEncryptionModes=TKIPandAESEncryption'
      '&w.BeaconType=WPAand11i&w.WEPEncryptionLevel=104-bit&w.WEPKeyIndex=1';
  if (wifiPassword != null && wifiPassword.isNotEmpty) {
    body += '&k.PreSharedKey=${e(wifiPassword)}';
  }
  body += '&x.X_HW_Token=${e(token)}';
  final url =
      '/html/amp/wlanbasic/set.cgi?w=InternetGatewayDevice.X_HW_DEBUG.AMP.WifiCoverSetWlanBasic'
      '&y=$domain&z=$domain.WPS&k=$domain.PreSharedKey.1'
      '&RequestFile=html/amp/wlanbasic/WlanBasic.asp';
  _HwConn? c;
  try {
    c = await _HwConn.open(uri);
    final r = await c.send('POST', url,
        referer: '$base/html/amp/wlanbasic/WlanBasic.asp',
        reqBody: body,
        cookie: sid);
    c.close();
    return r.status == 200;
  } catch (_) {
    c?.close();
    return false;
  }
}

/// يغيّر اسم (SSID) وكلمة مرور الواي‑فاي لراوتر هواوي على **النطاقين** 2.4 و5G
/// بنفس القيم. اترك [wifiPassword] فارغاً للإبقاء على كلمة المرور الحالية.
///
/// كل نطاق يُطبَّق بنداء set.cgi مستقل؛ وبعد كل تطبيق يُعاد تشغيل الواي‑فاي
/// (~10ث) وتسقط الجلسة، لذا ننتظر ونُعيد الدخول بين النطاقين. المجموع ~25-30ث.
Future<({bool ok, String? error})> setHuaweiWifi({
  required String host,
  required String username,
  required String password,
  required String ssid,
  String? wifiPassword,
}) async {
  const c1 = 'InternetGatewayDevice.LANDevice.1.WLANConfiguration.1'; // 2.4G
  const c5 = 'InternetGatewayDevice.LANDevice.1.WLANConfiguration.5'; // 5G

  var session = await _huaweiLogin(host, username, password);
  if (session == null) {
    return (ok: false, error: 'تعذّر تسجيل الدخول للراوتر (تحقّق من كلمة المرور).');
  }
  var wlan = await _huaweiReadWlan(session.base, session.sid);
  if (wlan == null) return (ok: false, error: 'تعذّر قراءة إعدادات الواي‑فاي.');

  // 1) النطاق 2.4GHz
  final ok24 = await _huaweiSetBand(
      base: session.base,
      sid: session.sid,
      domain: c1,
      standard: '11bgn',
      ssid: ssid,
      wifiPassword: wifiPassword,
      token: wlan.token);
  if (!ok24) return (ok: false, error: 'تعذّر تطبيق إعدادات 2.4GHz.');

  // انتظر إعادة تشغيل الواي‑فاي ثم أعد الدخول (الجلسة تسقط).
  await Future<void>.delayed(const Duration(seconds: 11));
  session = await _huaweiLogin(host, username, password) ?? session;
  wlan = await _huaweiReadWlan(session.base, session.sid);
  if (wlan == null) {
    return (
      ok: false,
      error: 'طُبّق 2.4GHz لكن تعذّر إكمال 5GHz — أعد المحاولة بعد لحظات.'
    );
  }

  // 2) النطاق 5GHz
  final ok5 = await _huaweiSetBand(
      base: session.base,
      sid: session.sid,
      domain: c5,
      standard: '11ac',
      ssid: ssid,
      wifiPassword: wifiPassword,
      token: wlan.token);
  if (!ok5) {
    return (ok: false, error: 'طُبّق 2.4GHz لكن تعذّر تطبيق 5GHz.');
  }

  await Future<void>.delayed(const Duration(seconds: 6));
  _hwSessions.remove(host); // الجلسة المحفوظة للقراءة لم تعد صالحة بعد التغيير.
  return (ok: true, error: null);
}

// ======================= TP-Link كلاسيكي (TL-WR940N/841N) =======================
// خادم "Router Webserver"، صفحات /userRpm/*.htm. الوصفة مؤكّدة على جهاز حقيقي:
// الدخول = كوكي Authorization=Basic base64(user:md5(password)) ثم
// GET /userRpm/LoginRpm.htm?Save=Save يرجّع في جسمه رمز جلسة 16-حرف بالمسار
// /<TOKEN>/userRpm/… تُقرأ/تُكتب الصفحات تحته بنفس الكوكي. (ليس Archer الحديث.)

String _md5hex(String s) => crypto.md5.convert(utf8.encode(s)).toString();

/// يحلّل محتوى `new Array( … )` مع احترام السلاسل المقتبسة.
List<String>? _tplArray(String body, String varName) {
  final m = RegExp('$varName\\s*=\\s*new Array\\(([\\s\\S]*?)\\)\\s*;')
      .firstMatch(body);
  if (m == null) return null;
  final s = m.group(1)!;
  final out = <String>[];
  var i = 0;
  while (i < s.length) {
    while (i < s.length && (s[i] == ' ' || s[i] == ',' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) {
      i++;
    }
    if (i >= s.length) break;
    if (s[i] == '"') {
      final j = s.indexOf('"', i + 1);
      out.add(s.substring(i + 1, j < 0 ? s.length : j));
      i = (j < 0 ? s.length : j) + 1;
    } else {
      var j = i;
      while (j < s.length && s[j] != ',') {
        j++;
      }
      out.add(s.substring(i, j).trim());
      i = j;
    }
  }
  return out;
}

/// يسجّل الدخول لراوتر TP-Link كلاسيكي؛ يرجع (الكوكي، رمز الجلسة) أو null.
Future<({String cookie, String token})?> _tplinkLogin(
    HttpClient client, String host, String user, String password) async {
  final cookie =
      'Authorization=Basic ${base64Encode(utf8.encode('$user:${_md5hex(password)}'))}';
  final req = await client
      .getUrl(Uri.parse('http://$host/userRpm/LoginRpm.htm?Save=Save'));
  req.followRedirects = false;
  req.headers.set('Cookie', cookie);
  req.headers.set('Referer', 'http://$host/userRpm/LoginRpm.htm');
  final resp = await req.close().timeout(_timeout);
  final body = await resp.transform(utf8.decoder).join();
  final token = RegExp(r'/([A-Z]{16})/userRpm').firstMatch(body)?.group(1);
  if (token == null) return null;
  return (cookie: cookie, token: token);
}

/// GET صفحة userRpm تحت رمز الجلسة.
Future<String> _tplGet(HttpClient client, String host, String cookie,
    String token, String pathAndQuery) async {
  final req = await client
      .getUrl(Uri.parse('http://$host/$token/userRpm/$pathAndQuery'));
  req.headers.set('Cookie', cookie);
  req.headers.set('Referer', 'http://$host/$token/userRpm/Index.htm');
  final resp = await req.close().timeout(_timeout);
  return resp.transform(utf8.decoder).join();
}

/// يحوّل مصفوفة DHCPDynList (اسم، MAC، IP، مدّة…×N) إلى قائمة أجهزة متصلة.
List<ConnectedClient> _parseTplinkDhcp(String body) {
  final arr = _tplArray(body, 'DHCPDynList');
  if (arr == null) return const [];
  final out = <ConnectedClient>[];
  for (var i = 0; i + 3 < arr.length; i += 4) {
    final name = arr[i].trim();
    final mac = arr[i + 1].trim();
    final ip = arr[i + 2].trim();
    if (mac.isEmpty && ip.isEmpty) continue;
    out.add(ConnectedClient(
        name: name.isEmpty ? (ip.isEmpty ? mac : ip) : name, ip: ip, mac: mac));
  }
  return out;
}

// ============ TP-Link كلاسيكي بكلمة مرور فقط (TL-WR940N/845N بإصدارات حديثة) ============
// الوصفة من صفحات الجهاز نفسه (login/tpEncrypt.js) ومؤكّدة على جهاز حقيقي (2026-12-17):
// POST login/getRsa.json ← {seq, rsa:{nn, mm}}. ثم مفتاح AES عشوائي (16 رقماً) وiv مثله،
// data = AES-CBC(JSON {name:"admin", password}) base64،
// sign = RSA PKCS#1 لـ "key=K&iv=I&h=md5(admin+password)&s=(seq+طول data)" بقطع 53 بايت،
// POST login/login.json بجسم "JSONDATA: {sign, data}\n" ← {valid, sessionId}.
// الصفحات تحت /<sessionId>/userRpm/ بكوكي Authorization=<seq>، ومصفوفاتها مشفّرة بنفس AES
// داخل <SCRIPT data-name="X">var X="base64"</SCRIPT>، وبعد الفك هي نفس مصفوفات الكلاسيكي.

class _TplRsaSession {
  const _TplRsaSession(this.cookie, this.token, this.key, this.iv);
  final String cookie, token, key, iv;
}

class _TplWrongPassword implements Exception {
  const _TplWrongPassword();
}

Future<String> _tplPost(HttpClient client, String url, String host, String body) async {
  final req = await client.postUrl(Uri.parse(url));
  req.headers.set('Content-Type', 'application/json; charset=UTF-8');
  req.headers.set('Referer', 'http://$host/');
  // خادم الراوتر لا يفهم الإرسال المجزّأ (chunked): الطول صريحاً.
  final bytes = utf8.encode(body);
  req.contentLength = bytes.length;
  req.add(bytes);
  final resp = await req.close().timeout(_timeout);
  final text = await resp.transform(utf8.decoder).join();
  if (resp.statusCode != 200) throw HttpException('HTTP ${resp.statusCode}');
  return text;
}

/// RSA لسلسلة طويلة بقطع 53 بايت، وكل قطعة بطول المفتاح كاملاً (أصفار في البداية).
String _tplRsaSign(String str, BigInt n, BigInt e) {
  final width = ((n.bitLength + 7) >> 3) * 2;
  final sb = StringBuffer();
  for (var pos = 0; pos < str.length; pos += 53) {
    final end = pos + 53 <= str.length ? pos + 53 : str.length;
    sb.write(_slpRsaBlock(str.substring(pos, end), n, e).padLeft(width, '0'));
  }
  return sb.toString();
}

/// {seq, n, e} إن كان الراوتر يستخدم دخول getRsa.json، وإلا null.
Future<({int seq, BigInt n, BigInt e})?> _tplRsaKey(HttpClient client, String host) async {
  try {
    final j = jsonDecode(await _tplPost(client, 'http://$host/login/getRsa.json', host, ''));
    final rsa = j is Map ? j['rsa'] : null;
    final seq = j is Map ? int.tryParse('${j['seq']}') : null;
    if (rsa is! Map || seq == null) return null;
    return (
      seq: seq,
      n: BigInt.parse('${rsa['nn']}', radix: 16),
      e: BigInt.parse('${rsa['mm']}', radix: 16),
    );
  } catch (_) {
    return null;
  }
}

/// هل يستخدم هذا الراوتر دخول «كلمة المرور فقط» المشفّر (getRsa.json)؟
Future<bool> tplinkHasRsaLogin(String host) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    return await _tplRsaKey(client, _host(host)) != null;
  } finally {
    client.close(force: true);
  }
}

/// يرمي _TplWrongPassword إن رفض الراوتر كلمة المرور، وnull إن لم يكن من هذا النوع.
Future<_TplRsaSession?> _tplinkRsaLogin(HttpClient client, String host, String password) async {
  final k = await _tplRsaKey(client, host);
  if (k == null) return null;
  final key = _slp16();
  final iv = _slp16();
  final data = _slpAesEnc(key, iv, jsonEncode({'name': 'admin', 'password': password}));
  final hash = _md5hex('admin$password');
  final sign = _tplRsaSign('key=$key&iv=$iv&h=$hash&s=${k.seq + data.length}', k.n, k.e);
  final reply = jsonDecode(await _tplPost(client, 'http://$host/login/login.json', host,
      'JSONDATA: ${jsonEncode({'sign': sign, 'data': data})}\n'));
  if (reply is! Map || reply['valid'] != true) throw const _TplWrongPassword();
  final token = '${reply['sessionId'] ?? ''}';
  if (token.isEmpty) throw const _TplWrongPassword();
  return _TplRsaSession('Authorization=${k.seq}', token, key, iv);
}

/// يفك مصفوفات الصفحة المشفّرة ويضيفها نصاً عادياً بعدها، فتقرأها محلّلات الكلاسيكي.
String _tplDecryptEmbedded(String body, String key, String iv) {
  final sb = StringBuffer(body);
  final re = RegExp(r'data-name="(\w+)"[^>]*>\s*var\s+\w+\s*=\s*"([^"]*)"');
  for (final m in re.allMatches(body)) {
    try {
      sb
        ..write('\n')
        ..write(_slpAesDec(key, iv, m.group(2)!));
    } catch (_) {}
  }
  return sb.toString();
}

/// يقرأ اسم الواي‑فاي والأجهزة المتصلة من TP-Link كلاسيكي بدخول «كلمة المرور فقط».
Future<DeviceLiveResult> fetchTplinkRsaLive({required String host, required String password}) async {
  final h = _host(host);
  final client = HttpClient()..connectionTimeout = _timeout;
  try {
    final _TplRsaSession? s;
    try {
      s = await _tplinkRsaLogin(client, h, password);
    } on _TplWrongPassword {
      return const DeviceLiveResult(
          online: true, error: 'كلمة المرور غير صحيحة، أو أن أحداً داخل إلى صفحة الراوتر الآن.');
    }
    if (s == null) {
      return const DeviceLiveResult(online: true, error: 'تعذّر تسجيل الدخول للراوتر (الطراز غير مدعوم).');
    }
    Future<String> page(String name) async =>
        _tplDecryptEmbedded(await _tplGet(client, h, s!.cookie, s.token, name), s.key, s.iv);
    final wlanPara = _tplArray(await page('WlanNetworkRpm.htm'), 'wlanPara');
    final ssid = (wlanPara != null && wlanPara.length > 3) ? wlanPara[3] : null;
    var clients = const <ConnectedClient>[];
    try {
      clients = _parseTplinkDhcp(await page('AssignedIpAddrListRpm.htm'));
    } catch (_) {}
    // خروج الجلسة كي لا يُقفل الراوتر أمام صاحبه (يسمح بمدير واحد).
    try {
      await _tplGet(client, h, s.cookie, s.token, 'LogoutRpm.htm');
    } catch (_) {}
    final m = NetworkDeviceMetrics(
      essid: (ssid != null && ssid.isNotEmpty) ? ssid : null,
      clients: clients.isEmpty ? null : clients,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (m.hasAnyValue) return DeviceLiveResult(online: true, metrics: m);
    return const DeviceLiveResult(online: true, error: 'تعذّر قراءة تفاصيل الراوتر.');
  } catch (e) {
    return DeviceLiveResult(online: true, error: 'تعذّر قراءة الراوتر: ${_short(e)}');
  } finally {
    client.close(force: true);
  }
}

// ============ TP-Link بنظام cgi_gdpr (TL-WR845N وأمثاله، صفحة «كلمة المرور فقط») ============
// مؤكّد على جهاز حقيقي (2026-12-18) ومن صفحات الجهاز نفسه (js/lib.js وjs/tpEncrypt.js):
// POST /cgi?8 "[/cgi/getParm#0,0,0,0,0,0#0,0,0,0,0,0]0,0\r\n" ← var nn، var ee، var seq.
// مفتاح AES ‏16 رقماً وiv مثله (CBC/PKCS7، base64). الطلبات إلى /cgi_gdpr بجسم
// "sign=S\r\ndata=D\r\n"، وS = RSA بلا حشو بقطع 64 بايتاً (أصفار في آخر القطعة) وكل قطعة 128 حرف hex:
//   الدخول: "key=K&iv=I&h=md5(admin+pw)&s=(seq+طول D)"، وغيره: "h=...&s=...".
// الدخول يرجع كوكي JSESSIONID. **الجلسة مربوطة باتصال TCP الدخول**: كل الطلبات بعدها على الاتصال
// نفسه (keep-alive) ومعها الكوكي، وبعد GET / وإلا يرد الراوتر 500. لذلك عميل HTTP صغير على Socket واحد.

/// اتصال HTTP/1.1 واحد يبقى مفتوحاً، ويحفظ الكوكي من الردود.
class _OneConnection {
  _OneConnection._(this._socket, this._host) {
    _socket.listen((d) {
      _buf.add(d);
      _wake?.call();
    }, onDone: () {
      _closed = true;
      _wake?.call();
    }, onError: (_) {
      _closed = true;
      _wake?.call();
    });
  }

  static Future<_OneConnection> open(String host) async {
    final i = host.lastIndexOf(':');
    final name = i > 0 ? host.substring(0, i) : host;
    final port = i > 0 ? int.tryParse(host.substring(i + 1)) ?? 80 : 80;
    return _OneConnection._(await Socket.connect(name, port, timeout: _timeout), host);
  }

  final Socket _socket;
  final String _host;
  final _buf = BytesBuilder();
  void Function()? _wake;
  bool _closed = false;
  String cookie = '';

  Future<({int status, String body})> send(String method, String path, {String body = '', String referer = ''}) async {
    final bytes = utf8.encode(body);
    final head = StringBuffer()
      ..write('$method $path HTTP/1.1\r\n')
      ..write('Host: $_host\r\n')
      ..write('Accept: */*\r\n')
      ..write('Content-Type: text/plain\r\n')
      ..write('Origin: http://$_host\r\n')
      ..write('Referer: http://$_host/$referer\r\n');
    if (cookie.isNotEmpty) head.write('Cookie: $cookie\r\n');
    // خادم الراوتر لا يفهم الإرسال المجزّأ: الطول صريحاً.
    if (method == 'POST') head.write('Content-Length: ${bytes.length}\r\n');
    head.write('Connection: keep-alive\r\n\r\n');
    _socket.add(utf8.encode(head.toString()));
    if (method == 'POST') _socket.add(bytes);
    return _read().timeout(_timeout);
  }

  Future<({int status, String body})> _read() async {
    while (true) {
      final r = _parse();
      if (r != null) return r;
      if (_closed) throw const SocketException('الراوتر أغلق الاتصال');
      final c = Completer<void>();
      _wake = () {
        if (!c.isCompleted) c.complete();
      };
      await c.future;
      _wake = null;
    }
  }

  // رد كامل من أول المخزن، أو null إن لم يكتمل بعد.
  ({int status, String body})? _parse() {
    final all = _buf.toBytes();
    final s = latin1.decode(all);
    final end = s.indexOf('\r\n\r\n');
    if (end < 0) return null;
    final head = s.substring(0, end);
    var p = end + 4;
    final out = BytesBuilder();
    if (RegExp(r'transfer-encoding:\s*chunked', caseSensitive: false).hasMatch(head)) {
      while (true) {
        final nl = s.indexOf('\r\n', p);
        if (nl < 0) return null;
        final len = int.tryParse(s.substring(p, nl).split(';').first.trim(), radix: 16);
        if (len == null) throw const FormatException('رد مجزّأ غير صالح');
        if (len == 0) {
          final fin = s.indexOf('\r\n', nl + 2);
          if (fin < 0) return null;
          p = fin + 2;
          break;
        }
        if (all.length < nl + 2 + len + 2) return null;
        out.add(all.sublist(nl + 2, nl + 2 + len));
        p = nl + 2 + len + 2;
      }
    } else {
      final m = RegExp(r'content-length:\s*(\d+)', caseSensitive: false).firstMatch(head);
      final len = m == null ? 0 : int.parse(m.group(1)!);
      if (all.length < p + len) return null;
      out.add(all.sublist(p, p + len));
      p += len;
    }
    final rest = all.sublist(p);
    _buf
      ..clear()
      ..add(rest);
    for (final m in RegExp(r'set-cookie:\s*([^;\r\n]+)', caseSensitive: false).allMatches(head)) {
      final c = m.group(1)!.trim();
      if (!c.contains('deleted')) cookie = c;
    }
    final status = int.tryParse(head.split(' ').elementAtOrNull(1) ?? '') ?? 0;
    return (status: status, body: utf8.decode(out.toBytes(), allowMalformed: true));
  }

  void close() => _socket.destroy();
}

/// RSA بلا حشو: قطع 64 بايتاً بأصفار في آخرها، وكل قطعة 128 حرف hex.
String _gdprRsa(String str, BigInt n, BigInt e) {
  final msg = utf8.encode(str);
  final sb = StringBuffer();
  for (var pos = 0; pos < msg.length; pos += 64) {
    final block = Uint8List(64)..setRange(0, (msg.length - pos).clamp(0, 64), msg, pos);
    var m = BigInt.zero;
    for (final b in block) {
      m = (m << 8) | BigInt.from(b);
    }
    sb.write(m.modPow(e, n).toRadixString(16).padLeft(128, '0'));
  }
  return sb.toString();
}

class _GdprSession {
  _GdprSession(this.conn, this.n, this.e, this.seq, this.key, this.iv, this.hash);
  final _OneConnection conn;
  final BigInt n, e;
  final int seq;
  final String key, iv, hash;

  Future<({int status, String text})> call(String plain, {bool login = false, String referer = 'mainFrame.htm'}) async {
    final data = _slpAesEnc(key, iv, plain);
    final sign = _gdprRsa('${login ? 'key=$key&iv=$iv&' : ''}h=$hash&s=${seq + data.length}', n, e);
    final r = await conn.send('POST', '/cgi_gdpr', body: 'sign=$sign\r\ndata=$data\r\n', referer: referer);
    var text = r.body;
    if (r.status == 200) {
      try {
        text = _slpAesDec(key, iv, r.body);
      } catch (_) {}
    }
    return (status: r.status, text: text);
  }
}

/// {n, e, seq} من /cgi?8، أو null إن لم يكن الراوتر من هذا النوع.
Future<({BigInt n, BigInt e, int seq})?> _gdprParm(_OneConnection c) async {
  final r = await c.send('POST', '/cgi?8', body: '[/cgi/getParm#0,0,0,0,0,0#0,0,0,0,0,0]0,0\r\n');
  if (r.status != 200) return null;
  final nn = RegExp(r'var nn="([0-9A-Fa-f]+)"').firstMatch(r.body)?.group(1);
  final ee = RegExp(r'var ee="([0-9A-Fa-f]+)"').firstMatch(r.body)?.group(1);
  final seq = int.tryParse(RegExp(r'var seq="(\d+)"').firstMatch(r.body)?.group(1) ?? '');
  if (nn == null || ee == null || seq == null) return null;
  return (n: BigInt.parse(nn, radix: 16), e: BigInt.parse(ee, radix: 16), seq: seq);
}

/// هل هذا TP-Link بنظام cgi_gdpr (TL-WR845N وأمثاله)؟
Future<bool> tplinkHasGdprLogin(String host) async {
  _OneConnection? c;
  try {
    c = await _OneConnection.open(_host(host));
    return await _gdprParm(c) != null;
  } catch (_) {
    return false;
  } finally {
    c?.close();
  }
}

/// يقرأ أسماء الواي‑فاي والأجهزة المتصلة من TP-Link بنظام cgi_gdpr.
Future<DeviceLiveResult> fetchTplinkGdprLive({required String host, required String password}) async {
  final h = _host(host);
  _OneConnection? c;
  try {
    c = await _OneConnection.open(h);
    final k = await _gdprParm(c);
    if (k == null) {
      return const DeviceLiveResult(online: true, error: 'تعذّر تسجيل الدخول للراوتر (الطراز غير مدعوم).');
    }
    final s = _GdprSession(c, k.n, k.e, k.seq, _slp16(), _slp16(), _md5hex('admin$password'));
    final login = await s.call(
      '8\r\n[/cgi/login#0,0,0,0,0,0#0,0,0,0,0,0]0,2\r\nusername=admin\r\npassword=$password\r\n',
      login: true,
      referer: '',
    );
    if (login.status != 200 || !login.text.contains(r'$.ret=0;')) {
      return const DeviceLiveResult(
          online: true, error: 'كلمة المرور غير صحيحة، أو أن أحداً داخل إلى صفحة الراوتر الآن.');
    }
    // الراوتر لا يقبل القراءة قبل فتح الصفحة الرئيسية بالجلسة.
    await c.send('GET', '/');
    final read = await s.call('5&5\r\n'
        '[LAN_WLAN#0,0,0,0,0,0#0,0,0,0,0,0]0,1\r\nSSID\r\n'
        '[LAN_HOST_ENTRY#0,0,0,0,0,0#0,0,0,0,0,0]1,4\r\nleaseTimeRemaining\r\nMACAddress\r\nhostName\r\nIPAddress\r\n');
    // خروج الجلسة كي لا يُقفل الراوتر أمام صاحبه (يسمح بمدير واحد).
    try {
      await s.call('8\r\n[/cgi/logout#0,0,0,0,0,0#0,0,0,0,0,0]0,0\r\n');
    } catch (_) {}
    if (read.status != 200) {
      return DeviceLiveResult(online: true, error: 'تعذّر قراءة تفاصيل الراوتر (HTTP ${read.status}).');
    }
    final parsed = _parseGdprRead(read.text);
    final m = NetworkDeviceMetrics(
      essid: parsed.ssid,
      clients: parsed.clients.isEmpty ? null : parsed.clients,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (m.hasAnyValue) return DeviceLiveResult(online: true, metrics: m);
    return const DeviceLiveResult(online: true, error: 'تعذّر قراءة تفاصيل الراوتر.');
  } catch (e) {
    return DeviceLiveResult(online: true, error: 'تعذّر قراءة الراوتر: ${_short(e)}');
  } finally {
    c?.close();
  }
}

/// يفتح جلسة cgi_gdpr (طلب المفتاح، الدخول، ثم GET /) وينفّذ [work]، ثم يخرج إن طُلب.
/// يرمي _TplWrongPassword إن رُفضت كلمة المرور، وStateError إن لم يكن الراوتر من هذا النوع.
Future<T> _gdprSession<T>(String h, String password, Future<T> Function(_GdprSession s) work,
    {bool logout = true}) async {
  final c = await _OneConnection.open(h);
  try {
    final k = await _gdprParm(c);
    if (k == null) throw StateError('not gdpr');
    final s = _GdprSession(c, k.n, k.e, k.seq, _slp16(), _slp16(), _md5hex('admin$password'));
    final login = await s.call(
      '8\r\n[/cgi/login#0,0,0,0,0,0#0,0,0,0,0,0]0,2\r\nusername=admin\r\npassword=$password\r\n',
      login: true,
      referer: '',
    );
    if (login.status != 200 || !login.text.contains(r'$.ret=0;')) throw const _TplWrongPassword();
    await c.send('GET', '/');
    try {
      return await work(s);
    } finally {
      if (logout) {
        try {
          await s.call('8\r\n[/cgi/logout#0,0,0,0,0,0#0,0,0,0,0,0]0,0\r\n');
        } catch (_) {}
      }
    }
  } finally {
    c.close();
  }
}

/// أمر واحد في طلب cgi_gdpr: النوع (1 قراءة، 2 كتابة، 5 قائمة، 7 عملية) والكائن والحقول.
String _gdprActs(List<({int type, String oid, String stack, List<String> attrs})> acts) {
  final sb = StringBuffer(acts.map((a) => a.type).join('&'))..write('\r\n');
  for (var i = 0; i < acts.length; i++) {
    final a = acts[i];
    sb.write('[${a.oid}#${a.stack}#0,0,0,0,0,0]$i,${a.attrs.length}\r\n');
    for (final x in a.attrs) {
      sb.write('$x\r\n');
    }
  }
  return sb.toString();
}

bool _gdprOk(({int status, String text}) r) => r.status == 200 && RegExp(r'\[error\]0\s*$').hasMatch(r.text);

/// الشبكات اللاسلكية: الكتلة (stack) والاسم ووضع الحماية، بترتيب الراوتر (2.4 أولاً).
List<({String stack, String ssid, String beacon})> _gdprBands(String text) {
  final out = <({String stack, String ssid, String beacon})>[];
  String? stack;
  var ssid = '', beacon = '';
  void flush() {
    if (stack != null) out.add((stack: stack!, ssid: ssid, beacon: beacon));
    stack = null;
    ssid = '';
    beacon = '';
  }

  for (final line in const LineSplitter().convert(text)) {
    final m = RegExp(r'^\[([0-9,]+)\]').firstMatch(line);
    if (m != null) {
      flush();
      stack = m.group(1);
    } else if (line.startsWith('SSID=')) {
      ssid = line.substring(5);
    } else if (line.startsWith('BeaconType=')) {
      beacon = line.substring(11);
    }
  }
  flush();
  return out;
}

/// يغيّر اسم الواي فاي (وكلمة مروره إن أُعطيت) في TP-Link بنظام cgi_gdpr.
/// الشبكة الأولى تأخذ [ssid]، والأخرى (5G) تتبعها إن كان اسمها اسم الأولى مع لاحقة مثل «_5G».
Future<({bool ok, String? error})> setTplinkGdprWifi({
  required String host,
  required String password,
  required String ssid,
  String? wifiPassword,
}) async {
  final name = ssid.trim();
  if (name.isEmpty || utf8.encode(name).length > 32 || name.contains(RegExp(r'[\r\n]'))) {
    return (ok: false, error: 'اسم الواي فاي يجب أن يكون من 1 إلى 32 حرفاً.');
  }
  final psk = wifiPassword;
  if (psk != null && !RegExp(r'^[\x20-\x7E]{8,63}$').hasMatch(psk)) {
    return (ok: false, error: 'كلمة مرور الواي فاي يجب أن تكون من 8 إلى 63 حرفاً إنجليزياً.');
  }
  try {
    return await _gdprSession(_host(host), password, (s) async {
      final read = await s.call('5\r\n[LAN_WLAN#0,0,0,0,0,0#0,0,0,0,0,0]0,2\r\nSSID\r\nBeaconType\r\n');
      final bands = read.status == 200 ? _gdprBands(read.text) : const <({String stack, String ssid, String beacon})>[];
      if (bands.isEmpty) return (ok: false, error: 'تعذّر قراءة إعدادات الواي فاي من الراوتر.');
      final old = bands.first.ssid;
      final acts = <({int type, String oid, String stack, List<String> attrs})>[];
      for (var i = 0; i < bands.length; i++) {
        final b = bands[i];
        String? next;
        if (i == 0) {
          next = name;
        } else if (old.isNotEmpty && b.ssid == old) {
          next = name;
        } else if (old.isNotEmpty && b.ssid.startsWith(old)) {
          next = '$name${b.ssid.substring(old.length)}';
        }
        final attrs = <String>[
          if (next != null && next != b.ssid || i == 0) 'SSID=${next ?? b.ssid}',
          if (psk != null && b.beacon == 'Basic') ...[
            'BeaconType=11i',
            'IEEE11iAuthenticationMode=PSKAuthentication',
            'IEEE11iEncryptionModes=AESEncryption',
          ],
          if (psk != null) 'X_TP_PreSharedKey=$psk',
        ];
        if (attrs.isNotEmpty) acts.add((type: 2, oid: 'LAN_WLAN', stack: b.stack, attrs: attrs));
      }
      final r = await s.call(_gdprActs(acts));
      if (_gdprOk(r)) return (ok: true, error: null);
      return (ok: false, error: 'رفض الراوتر التغيير (${r.status}).');
    });
  } on _TplWrongPassword {
    return (ok: false, error: 'كلمة مرور الراوتر غير صحيحة، أو أن أحداً داخل إلى صفحة الراوتر الآن.');
  } catch (e) {
    return (ok: false, error: 'تعذّر التغيير: ${_short(e)}');
  }
}

/// يعيد تشغيل TP-Link بنظام cgi_gdpr. الراوتر قد يقطع الاتصال قبل الرد: نعدّه نجاحاً.
Future<({bool ok, String? error})> rebootTplinkGdpr({required String host, required String password}) async {
  try {
    return await _gdprSession(_host(host), password, (s) async {
      try {
        final r = await s.call('7\r\n[ACT_REBOOT#0,0,0,0,0,0#0,0,0,0,0,0]0,0\r\n');
        if (r.status != 200) return (ok: false, error: 'رفض الراوتر إعادة التشغيل (${r.status}).');
      } on SocketException {
        // انقطع الاتصال لأن الراوتر بدأ يعيد التشغيل.
      } on TimeoutException {
        // كذلك.
      }
      return (ok: true, error: null);
    }, logout: false);
  } on _TplWrongPassword {
    return (ok: false, error: 'كلمة مرور الراوتر غير صحيحة، أو أن أحداً داخل إلى صفحة الراوتر الآن.');
  } catch (e) {
    return (ok: false, error: 'تعذّرت إعادة التشغيل: ${_short(e)}');
  }
}

/// أول SSID غير فارغ، والأجهزة من كتل LAN_HOST_ENTRY.
({String? ssid, List<ConnectedClient> clients}) _parseGdprRead(String text) {
  String? ssid;
  final clients = <ConnectedClient>[];
  Map<String, String>? host;
  void flush() {
    final x = host;
    if (x == null) return;
    final ip = x['IPAddress'] ?? '';
    final mac = x['MACAddress'] ?? '';
    final name = (x['hostName'] ?? '').trim();
    if (ip.isNotEmpty || mac.isNotEmpty) {
      clients.add(ConnectedClient(name: name.isEmpty ? (ip.isEmpty ? mac : ip) : name, ip: ip, mac: mac));
    }
    host = null;
  }

  for (final line in const LineSplitter().convert(text)) {
    if (line.startsWith('[')) {
      flush();
      continue;
    }
    final i = line.indexOf('=');
    if (i < 0) continue;
    final k = line.substring(0, i);
    final v = line.substring(i + 1);
    if (k == 'SSID') {
      if (ssid == null && v.trim().isNotEmpty) ssid = v.trim();
    } else if (const {'leaseTimeRemaining', 'MACAddress', 'hostName', 'IPAddress'}.contains(k)) {
      (host ??= {})[k] = v;
    }
  }
  flush();
  return (ssid: ssid, clients: clients);
}

const _tplRsaNoWrite = 'تغيير الواي فاي من التطبيق غير مدعوم لهذا الإصدار من الراوتر بعد.';

/// يقرأ اسم الواي‑فاي والأجهزة المتصلة من راوتر TP-Link.
/// يكشف تلقائياً نوع Archer الحديث (SLP على :8443) ويوجّه إليه؛ وإلا الكلاسيكي.
Future<DeviceLiveResult> fetchTplinkLive({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  if (await _tplIsArcher(h)) {
    return fetchTplinkArcherLive(host: h, password: password);
  }
  if (await tplinkHasRsaLogin(h)) return fetchTplinkRsaLive(host: h, password: password);
  if (await tplinkHasGdprLogin(h)) return fetchTplinkGdprLive(host: h, password: password);
  final user = username.trim().isEmpty ? 'admin' : username.trim();
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final s = await _tplinkLogin(client, h, user, password);
    if (s == null) {
      return const DeviceLiveResult(
        online: true,
        error:
            'تعذّر تسجيل الدخول للراوتر (تحقّق من كلمة المرور، أو الطراز غير مدعوم).',
      );
    }
    final wlan = await _tplGet(client, h, s.cookie, s.token, 'WlanNetworkRpm.htm');
    final wlanPara = _tplArray(wlan, 'wlanPara');
    final ssid =
        (wlanPara != null && wlanPara.length > 3) ? wlanPara[3] : null;

    var clients = const <ConnectedClient>[];
    try {
      final dhcp = await _tplGet(
          client, h, s.cookie, s.token, 'AssignedIpAddrListRpm.htm');
      clients = _parseTplinkDhcp(dhcp);
    } catch (_) {}

    final m = NetworkDeviceMetrics(
      essid: (ssid != null && ssid.isNotEmpty) ? ssid : null,
      clients: clients.isEmpty ? null : clients,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (m.hasAnyValue) return DeviceLiveResult(online: true, metrics: m);
    return const DeviceLiveResult(
        online: true, error: 'تعذّر قراءة تفاصيل الراوتر.');
  } catch (e) {
    return DeviceLiveResult(
        online: true, error: 'تعذّر قراءة الراوتر: ${_short(e)}');
  } finally {
    client.close(force: true);
  }
}

/// يبني رابط حفظ الإعدادات اللاسلكية (read-modify-write) مع تغيير SSID.
String _tplWlanSaveUrl(String token, List<String> p, String ssid1) {
  String e(String s) => Uri.encodeQueryComponent(s);
  String at(int i) => i < p.length ? p[i] : '';
  final parts = <String>[
    'ssid1=${e(ssid1)}',
    'ssid2=${e(at(16))}',
    'ssid3=${e(at(17))}',
    'ssid4=${e(at(18))}',
  ];
  if (at(19) != '0') parts.add('enssid2=2');
  if (at(20) != '0') parts.add('enssid3=2');
  if (at(21) != '0') parts.add('enssid4=2');
  parts.addAll([
    'region=${e(at(5))}',
    'band=0',
    'mode=${e(at(7))}',
    'chanWidth=${e(at(11))}',
    'channel=${e(at(10))}',
    'rate=${e(at(12))}',
  ]);
  if (at(8) != '0') parts.add('ap=1');
  if (at(9) != '0') parts.add('broadcast=2');
  if (at(22) != '0') parts.add('wdsbrl=2');
  parts.addAll([
    'brlssid=${e(at(23))}',
    'brlbssid=${e(at(24))}',
    'addrType=${e(at(56))}',
    'keytype=${e(at(25))}',
    'wepindex=${e(at(27))}',
    'authtype=${e(at(32))}',
    'keytext=${e(at(26))}',
    'Save=Save',
  ]);
  return 'WlanNetworkRpm.htm?${parts.join('&')}';
}

/// يبني رابط حفظ الأمان (read-modify-write) مع تغيير كلمة مرور WPA-PSK (pskSecret).
String _tplSecuritySaveUrl(String token, List<String> p, String psk) {
  String e(String s) => Uri.encodeQueryComponent(s);
  String at(int i) => i < p.length ? p[i] : '';
  final opts = at(3); // سلسلة خيارات: wep/wpa/psk = charAt(0/1/2)
  String opt(int i) => (opts.length > i) ? opts[i] : '1';
  final parts = <String>[
    'vapIdx=${e(at(17))}',
    'secType=3', // WPA-PSK/WPA2-PSK
    'pskSecOpt=${e(opt(2))}',
    'pskCipher=${e(at(14))}',
    'pskSecret=${e(psk)}',
    'interval=${e(at(11))}',
    'Save=Save',
  ];
  return 'WlanSecurityRpm.htm?${parts.join('&')}';
}

/// يغيّر اسم الواي‑فاي (SSID) و/أو كلمة المرور لراوتر TP-Link كلاسيكي.
/// اترك [wifiPassword] فارغاً للإبقاء على الكلمة الحالية. التغيير يقطع المتصلين
/// لحظات (إعادة تشغيل الراديو).
Future<({bool ok, String? error})> setTplinkWifi({
  required String host,
  required String username,
  required String password,
  required String ssid,
  String? wifiPassword,
}) async {
  final h = _host(host);
  if (await _tplIsArcher(h)) {
    return setTplinkArcherWifi(
        host: h, password: password, ssid: ssid, wifiPassword: wifiPassword);
  }
  if (await tplinkHasRsaLogin(h)) return (ok: false, error: _tplRsaNoWrite);
  if (await tplinkHasGdprLogin(h)) {
    return setTplinkGdprWifi(host: h, password: password, ssid: ssid, wifiPassword: wifiPassword);
  }
  final user = username.trim().isEmpty ? 'admin' : username.trim();
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    var s = await _tplinkLogin(client, h, user, password);
    if (s == null) {
      return (ok: false, error: 'تعذّر تسجيل الدخول للراوتر (تحقّق من كلمة المرور).');
    }
    // 1) كلمة المرور أولاً (إن طُلبت) — صفحة الأمان.
    if (wifiPassword != null && wifiPassword.isNotEmpty) {
      final sec = await _tplGet(client, h, s.cookie, s.token, 'WlanSecurityRpm.htm');
      final secPara = _tplArray(sec, 'wlanPara');
      if (secPara == null) return (ok: false, error: 'تعذّر قراءة إعدادات الأمان.');
      await _tplGet(client, h, s.cookie, s.token,
          _tplSecuritySaveUrl(s.token, secPara, wifiPassword));
      await Future<void>.delayed(const Duration(seconds: 4));
      s = await _tplinkLogin(client, h, user, password) ?? s;
    }
    // 2) اسم الشبكة (SSID) — صفحة اللاسلكي.
    final wlan = await _tplGet(client, h, s.cookie, s.token, 'WlanNetworkRpm.htm');
    final wlanPara = _tplArray(wlan, 'wlanPara');
    if (wlanPara == null) return (ok: false, error: 'تعذّر قراءة الإعدادات اللاسلكية.');
    await _tplGet(client, h, s.cookie, s.token,
        _tplWlanSaveUrl(s.token, wlanPara, ssid));
    await Future<void>.delayed(const Duration(seconds: 3));
    return (ok: true, error: null);
  } catch (e) {
    return (ok: false, error: 'تعذّر تطبيق الإعدادات: ${_short(e)}');
  } finally {
    client.close(force: true);
  }
}

// ======================= TP-Link Archer — بروتوكول SLP (منفذ 8443) =======================
// أجهزة Archer الحديثة (مثل Archer C20 v6): واجهة SPA على :8443، دخول بكلمة مرور فقط
// (اسم المستخدم دائماً admin). التشفير = شيفرة XOR مزدوجة لكلمة المرور + RSA + قناة AES.
// الوصفة مؤكّدة byte-exact من HAR + اختبار حيّ على جهاز حقيقي (2026-12-11). كل الطلبات
// POST /?code=N&asyn=M[&id=..]: HTTP_READ=2, HTTP_WRITE=1, HTTP_AUTH=7, HTTP_OP_GDPRCFG=16.
// قيد: الجهاز يسمح بجلسة أدمن واحدة؛ إن كان أحد داخلاً تُرفض القراءة (403).

const String _slpDict =
    'yLwVl0zKqws7LgKPRQ84Mdt708T1qQ3Ha7xv3H7NyU84p21BriUWBU43odz3iP4rBL3cD02KZciXTysVXiV8ngg6vL48rPJyAUw0HurW20xqxv9aYb4M9wK1Ae0wlro510qXeU07kV57fQMc8L6aLgMLwygtc0F10a0Dg70TOoouyFhdysuRMO51yY5ZlOZZLEal1h0t9YQW0Ko7oBwmCAHoic4HYbUyVeU3sfQ1xtXcPcf1aT303wAQhv66qzW';

final Random _slpRng = Random.secure();

/// شيفرة TP-Link XOR (securityEncode): تدمج [t] و[r] حرفاً بحرف عبر قاموس [dict].
/// للطرف الفارغ يُستخدم 187. كلمة المرور تمرّ بها مرّتين (تشفير مزدوج).
String _slpEncrypt(String t, [String? r, String? dict]) {
  r ??= 'RDpbLfCPsJZ7fiv';
  final n = dict ?? _slpDict;
  final p = n.length;
  final h = t.length, a = r.length;
  final c = a < h ? h : a;
  final sb = StringBuffer();
  for (var y = 0; y < c; y++) {
    var i = 187, s = 187;
    if (h <= y) {
      s = r.codeUnitAt(y);
    } else if (a <= y) {
      i = t.codeUnitAt(y);
    } else {
      i = t.codeUnitAt(y);
      s = r.codeUnitAt(y);
    }
    sb.write(n[((i ^ s) % p + p) % p]);
  }
  return sb.toString();
}

/// RSA PKCS#1 v1.5 (نوع 2) لكتلة قصيرة؛ مفتاح hex. يُرجّع hex زوجي الطول.
String _slpRsaBlock(String str, BigInt n, BigInt e) {
  final k = (n.bitLength + 7) >> 3;
  final msg = utf8.encode(str);
  final ba = Uint8List(k);
  var p = k;
  for (var i = msg.length - 1; i >= 0; i--) {
    ba[--p] = msg[i];
  }
  ba[--p] = 0;
  while (p > 2) {
    ba[--p] = _slpRng.nextInt(255) + 1; // بايت حشو غير صفري
  }
  ba[--p] = 2;
  ba[--p] = 0;
  var m = BigInt.zero;
  for (final b in ba) {
    m = (m << 8) + BigInt.from(b);
  }
  var h = m.modPow(e, n).toRadixString(16);
  if (h.length.isOdd) h = '0$h';
  return h;
}

/// RSA لسلسلة أطول: تقسيم لقطع 53 بايت وربط النواتج hex.
String _slpRsaStr(String str, BigInt n, BigInt e) {
  final sb = StringBuffer();
  var pos = 0;
  while (pos < str.length) {
    final end = (pos + 53 <= str.length) ? pos + 53 : str.length;
    sb.write(_slpRsaBlock(str.substring(pos, end), n, e));
    pos += 53;
  }
  return sb.toString();
}

String _slp16() {
  final sb = StringBuffer();
  while (sb.length < 16) {
    sb.write(_slpRng.nextInt(10));
  }
  return sb.toString().substring(0, 16);
}

String _slpAesEnc(String key, String iv, String plain) {
  final enc = aeslib.Encrypter(
      aeslib.AES(aeslib.Key.fromUtf8(key), mode: aeslib.AESMode.cbc));
  return enc.encrypt(plain, iv: aeslib.IV.fromUtf8(iv)).base64;
}

String _slpAesDec(String key, String iv, String b64) {
  final enc = aeslib.Encrypter(
      aeslib.AES(aeslib.Key.fromUtf8(key), mode: aeslib.AESMode.cbc));
  return enc.decrypt(aeslib.Encrypted.fromBase64(b64.trim()),
      iv: aeslib.IV.fromUtf8(iv));
}

class _ArcherSession {
  final BigInt n, e;
  final int seq;
  final String key, iv, id;
  _ArcherSession(this.n, this.e, this.seq, this.key, this.iv, this.id);
}

Future<({int status, String body})> _slpPost(
    HttpClient c, String host, String path, String body) async {
  final bytes = utf8.encode(body);
  final req = await c.postUrl(Uri.parse('https://$host:8443$path'));
  req.followRedirects = false;
  req.headers.set('Content-Type', 'text/plain;charset=UTF-8');
  req.headers.set('Accept', 'text/plain, */*; q=0.01');
  req.headers.set('Origin', 'https://$host:8443');
  req.headers.set('Referer', 'https://$host:8443/');
  req.headers.set('X-Requested-With', 'XMLHttpRequest');
  // مهم: تعيين الطول صراحةً (حتى للجسم الفارغ) لإرسال Content-Length بدل
  // ترميز chunked — وإلا يعطي الخادم 408 ولا يُصدر مفتاح RSA عند getRsa.
  req.contentLength = bytes.length;
  if (bytes.isNotEmpty) req.add(bytes);
  final resp = await req.close().timeout(_timeout);
  final text = await resp.transform(utf8.decoder).join();
  return (status: resp.statusCode, body: text);
}

/// مصافحة الدخول الكاملة لـ Archer SLP. يُرجّع جلسة (مع مفاتيح AES) أو رمي خطأ موصوف.
Future<_ArcherSession> _archerLogin(
    HttpClient c, String host, String password) async {
  // 1) loginCheck → T (المفتاح) + DICT (القاموس)
  var r = await _slpPost(c, host, '/?code=2&asyn=1', '');
  final lines = r.body.split('\r\n');
  if (lines.length < 5 || lines[3].isEmpty || lines[4].isEmpty) {
    throw const _ArcherError('تعذّر بدء الدخول (استجابة غير متوقّعة).');
  }
  final t = lines[3], dict = lines[4];
  // 2) get → مفتاح RSA + seq
  r = await _slpPost(c, host, '/?code=16&asyn=0', 'get');
  final g = r.body.split('\r\n');
  if (g.length < 4 || g[1].isEmpty || g[2].isEmpty) {
    throw const _ArcherError(
        'الجهاز مشغول (جلسة أدمن أخرى نشطة). أغلق متصفح الراوتر وأعد المحاولة.');
  }
  final e = BigInt.parse(g[1], radix: 16);
  final n = BigInt.parse(g[2], radix: 16);
  final seq = int.tryParse(g[3].trim()) ?? 0;
  // 3) login — كلمة المرور: تشفير مزدوج ثم دمج مع T عبر DICT
  final loginId = _slpEncrypt(t, _slpEncrypt(password), dict);
  final id = Uri.encodeComponent(loginId);
  r = await _slpPost(c, host, '/?code=7&asyn=0&id=$id', '');
  if (!r.body.startsWith('00000')) {
    throw const _ArcherError('كلمة المرور غير صحيحة أو الجهاز مقفل مؤقتاً.');
  }
  // 4) set — مفتاح AES مشفّر بـ RSA
  final key = _slp16(), iv = _slp16();
  await _slpPost(
      c, host, '/?code=16&asyn=0&id=$id', 'set ${_slpRsaStr('k=$key&i=$iv', n, e)}');
  // 5) enable — تفعيل التشفير
  await _slpPost(c, host, '/?code=16&asyn=0', 'enable');
  return _ArcherSession(n, e, seq, key, iv, id);
}

class _ArcherError implements Exception {
  final String message;
  const _ArcherError(this.message);
  @override
  String toString() => message;
}

/// قراءة كتلة بيانات (code=2) عبر قناة AES. يُرجّع النص المفكوك أو null.
Future<String?> _archerRead(
    HttpClient c, String host, _ArcherSession s, String instr) async {
  final data = _slpAesEnc(s.key, s.iv, instr);
  final sign =
      _slpRsaStr('k=${s.key}&i=${s.iv}&s=${s.seq + data.length}', s.n, s.e);
  final r = await _slpPost(c, host, '/?code=2&asyn=1&id=${s.id}',
      'sign=$sign\r\ndata=$data');
  if (r.status != 200) return null;
  try {
    return _slpAesDec(s.key, s.iv, r.body);
  } catch (_) {
    return null;
  }
}

/// كتابة كتلة بيانات (code=1) عبر قناة AES.
Future<bool> _archerWrite(
    HttpClient c, String host, _ArcherSession s, String payload) async {
  final data = _slpAesEnc(s.key, s.iv, payload);
  final sign =
      _slpRsaStr('k=${s.key}&i=${s.iv}&s=${s.seq + data.length}', s.n, s.e);
  final r = await _slpPost(c, host, '/?code=1&asyn=0&id=${s.id}',
      'sign=$sign\r\ndata=$data');
  if (r.status != 200) return false;
  final dec = (() {
    try {
      return _slpAesDec(s.key, s.iv, r.body);
    } catch (_) {
      return r.body;
    }
  })();
  return dec.startsWith('00000');
}

/// يحوّل نص كتلة (`id ..\r\n<field> <value>..`) إلى خريطة الحقل→القيمة (أول ظهور).
/// القيم مُرمّزة URL (مثل %20) → تُفكّ.
Map<String, String> _archerFields(String block) {
  final out = <String, String>{};
  for (final line in block.split('\r\n')) {
    if (line.isEmpty || line.startsWith('0000') || line.startsWith('id ')) {
      continue;
    }
    final sp = line.indexOf(' ');
    if (sp <= 0) continue;
    final key = line.substring(0, sp);
    if (out.containsKey(key)) continue;
    out[key] = _slpDecode(line.substring(sp + 1));
  }
  return out;
}

/// فكّ ترميز قيمة من TP-Link (encodeURIComponent). آمن ضدّ القيم غير المُرمّزة.
String _slpDecode(String v) {
  try {
    return Uri.decodeComponent(v);
  } catch (_) {
    return v;
  }
}

/// يستخرج أسماء الأجهزة المتصلة من كتلة DHCP (9): أسطر `hostName <idx> <name>`.
/// الكتلة تمثّل قائمة عملاء DHCP النشطة في الراوتر، لذا نعتبرها متصلة الآن.
List<ConnectedClient> _archerHosts(String block) {
  final out = <ConnectedClient>[];
  for (final line in block.split('\r\n')) {
    if (!line.startsWith('hostName ')) continue;
    final rest = line.substring('hostName '.length);
    final sp = rest.indexOf(' ');
    if (sp < 0) continue;
    final name = _slpDecode(rest.substring(sp + 1).trim());
    if (name.isEmpty) continue;
    out.add(ConnectedClient(name: name, online: true));
  }
  return out;
}

/// يكشف إن كان الراوتر من نوع Archer الحديث (يحوّل إلى :8443) عبر طلب تحويل سريع.
Future<bool> _tplIsArcher(String host) => tplinkLooksArcher(host);

/// راوتر TP-Link بكلمة مرور فقط (Archer SLP)؟ الصفحة الرئيسية تحوّل إلى :8443
/// بترويسة أو بسكربت، وإلا نجرّب منفذ 8443 نفسه: الكلاسيكي لا يفتحه.
/// المنفذان قابلان للتغيير للاختبار فقط.
Future<bool> tplinkLooksArcher(String host, {int webPort = 80, int archerPort = 8443}) async {
  final c = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final req = await c.getUrl(Uri.parse('http://$host:$webPort/'));
    req.followRedirects = false;
    final resp = await req.close().timeout(const Duration(seconds: 5));
    final loc = resp.headers.value('location') ?? '';
    if (loc.contains(':8443')) {
      await resp.drain<void>();
      return true;
    }
    // أول 16 ك.ب تكفي لسكربت التحويل.
    final bytes = <int>[];
    await for (final chunk in resp.timeout(const Duration(seconds: 5))) {
      bytes.addAll(chunk);
      if (bytes.length > 16384) break;
    }
    if (utf8.decode(bytes, allowMalformed: true).contains(':8443')) return true;
  } catch (_) {
    // الصفحة الرئيسية لم تُجب: نكمل بفحص المنفذ.
  } finally {
    c.close(force: true);
  }
  try {
    final s = await Socket.connect(host, archerPort, timeout: const Duration(seconds: 3));
    s.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

/// يقرأ اسم الواي‑فاي (2.4G) وعدد/أسماء المتصلين من راوتر TP-Link Archer (SLP).
Future<DeviceLiveResult> fetchTplinkArcherLive({
  required String host,
  required String password,
}) async {
  final h = _host(host);
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final s = await _archerLogin(client, h, password);
    String? ssid;
    final b24 = await _archerRead(client, h, s, '33|1,1,0');
    if (b24 != null) {
      final f = _archerFields(b24);
      final v = f['cSsid'];
      if (v != null && v.isNotEmpty) ssid = v;
    }
    var clients = const <ConnectedClient>[];
    final hosts = await _archerRead(client, h, s, '9|1,0,0');
    if (hosts != null) clients = _archerHosts(hosts);

    final m = NetworkDeviceMetrics(
      essid: (ssid != null && ssid.isNotEmpty) ? ssid : null,
      clients: clients.isEmpty ? null : clients,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    if (m.hasAnyValue) return DeviceLiveResult(online: true, metrics: m);
    return const DeviceLiveResult(online: true, error: 'تعذّر قراءة تفاصيل الراوتر.');
  } on _ArcherError catch (e) {
    return DeviceLiveResult(online: true, error: e.message);
  } catch (e) {
    return DeviceLiveResult(online: true, error: 'تعذّر قراءة الراوتر: ${_short(e)}');
  } finally {
    client.close(force: true);
  }
}

/// يغيّر اسم الواي‑فاي (SSID) و/أو كلمة المرور لراوتر TP-Link Archer (SLP) — النطاقان.
/// read-modify-write: نقرأ الكتلة 33 لكل نطاق ونعيد كتابتها بتغيير cSsid/cPskSecret فقط
/// (نحافظ على إعدادات الأمان). التغيير يقطع المتصلين لحظات.
Future<({bool ok, String? error})> setTplinkArcherWifi({
  required String host,
  required String password,
  required String ssid,
  String? wifiPassword,
}) async {
  final h = _host(host);
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final s = await _archerLogin(client, h, password);
    // الحقول التي يرسلها التطبيق الأصلي عند الحفظ (نحافظ على الأمان كما هو).
    const keep = [
      'bEnable',
      'bBcastSsid',
      'bSecurityEnable',
      'uAuthType',
      'uWEPSecOpt',
      'uRadiusSecOpt',
      'uPSKSecOpt',
      'uRadiusEncryptType',
      'uPSKEncryptType',
      'uRadiusIp',
      'uRadiusPort',
      'cRadiusSecret',
      'uKeyType',
      'uDefaultKey',
    ];
    for (final band in ['1', '2']) {
      final block = await _archerRead(client, h, s, '33|$band,1,0');
      if (block == null) {
        return (ok: false, error: 'تعذّر قراءة إعدادات النطاق $band.');
      }
      final f = _archerFields(block);
      String enc(String v) => Uri.encodeComponent(v);
      final sb = StringBuffer();
      sb.write('id 33|$band,1,0\r\n');
      for (final k in keep) {
        if (f.containsKey(k)) sb.write('$k ${enc(f[k]!)}\r\n');
      }
      sb.write('cSsid ${enc(ssid)}\r\n');
      final pw = (wifiPassword != null && wifiPassword.isNotEmpty)
          ? wifiPassword
          : f['cPskSecret'];
      if (pw != null && pw.isNotEmpty) sb.write('cPskSecret ${enc(pw)}\r\n');
      sb.write('id 32|$band,0,0\r\nbEnabled 1\r\n');
      final ok = await _archerWrite(client, h, s, sb.toString());
      if (!ok) return (ok: false, error: 'تعذّر حفظ إعدادات النطاق $band.');
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return (ok: true, error: null);
  } on _ArcherError catch (e) {
    return (ok: false, error: e.message);
  } catch (e) {
    return (ok: false, error: 'تعذّر تطبيق الإعدادات: ${_short(e)}');
  } finally {
    client.close(force: true);
  }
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

// ======================= إعادة تشغيل الراوتر (هواوي، TP-Link كلاسيكي) =======================

const _rebootUnsupported =
    'هذا الطراز لا يقبل إعادة التشغيل من التطبيق بعد. أعد تشغيله من زر الطاقة.';

/// يعيد تشغيل راوتر هواوي (ONT) عبر set.cgi ResetBoard برمز الجلسة نفسه الذي
/// يستعمله تغيير الواي‑فاي. انقطاع الاتصال بعد الإرسال يعني غالباً أن الإعادة بدأت.
Future<({bool ok, String? error})> rebootHuawei({
  required String host,
  required String username,
  required String password,
}) async {
  final session = await _huaweiLogin(host, username, password);
  if (session == null) {
    return (ok: false, error: 'تعذّر تسجيل الدخول للراوتر (تحقّق من كلمة المرور).');
  }
  final wlan = await _huaweiReadWlan(session.base, session.sid);
  if (wlan == null) return (ok: false, error: 'تعذّر قراءة رمز الجلسة من الراوتر.');
  const urls = [
    '/html/ssmp/devmanage/set.cgi?x=InternetGatewayDevice.X_HW_DEBUG.SMP.DM.ResetBoard'
        '&RequestFile=html/ssmp/devmanage/cfgfile.asp',
    '/html/ssmp/accoutcfg/set.cgi?x=InternetGatewayDevice.X_HW_DEBUG.SMP.DM.ResetBoard'
        '&RequestFile=html/ssmp/accoutcfg/ontmngt.asp',
  ];
  for (final url in urls) {
    _HwConn? c;
    var sent = false;
    try {
      c = await _HwConn.open(Uri.parse(session.base));
      sent = true;
      final r = await c.send('POST', url,
          referer: '${session.base}/index.asp',
          reqBody: 'x.X_HW_Token=${Uri.encodeQueryComponent(wlan.token)}',
          cookie: session.sid);
      c.close();
      if (r.status == 200) {
        _hwSessions.remove(host);
        return (ok: true, error: null);
      }
    } catch (_) {
      c?.close();
      if (sent) {
        _hwSessions.remove(host);
        return (ok: true, error: null);
      }
      return (ok: false, error: 'تعذّر الوصول للراوتر.');
    }
  }
  return (ok: false, error: _rebootUnsupported);
}

/// يعيد تشغيل راوتر TP-Link كلاسيكي (SysRebootRpm). طرازات Archer الحديثة غير مدعومة بعد.
Future<({bool ok, String? error})> rebootTplink({
  required String host,
  required String username,
  required String password,
}) async {
  final h = _host(host);
  if (await _tplIsArcher(h) || await tplinkHasRsaLogin(h)) return (ok: false, error: _rebootUnsupported);
  if (await tplinkHasGdprLogin(h)) return rebootTplinkGdpr(host: h, password: password);
  final user = username.trim().isEmpty ? 'admin' : username.trim();
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final s = await _tplinkLogin(client, h, user, password);
    if (s == null) {
      return (ok: false, error: 'تعذّر تسجيل الدخول للراوتر (تحقّق من كلمة المرور).');
    }
    final page = 'http://$h/${s.token}/userRpm/SysRebootRpm.htm';
    final req = await client.getUrl(Uri.parse('$page?Reboot=Reboot'));
    req.followRedirects = false;
    req.headers.set('Cookie', s.cookie);
    req.headers.set('Referer', page);
    try {
      final resp = await req.close().timeout(_timeout);
      await resp.drain<void>();
      if (resp.statusCode >= 400) return (ok: false, error: _rebootUnsupported);
    } catch (_) {
      // انقطع الاتصال بعد الطلب: الراوتر بدأ إعادة التشغيل.
    }
    return (ok: true, error: null);
  } catch (_) {
    return (ok: false, error: 'تعذّر الوصول للراوتر.');
  } finally {
    client.close(force: true);
  }
}
