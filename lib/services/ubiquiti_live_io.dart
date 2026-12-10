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

/// GET/POST مع `Connection: close` (persistentConnection=false) — يتفادى
/// «Connection closed before full header» على خوادم هواوي ONT القديمة التي
/// لا تتعامل جيداً مع إعادة استخدام الاتصال. يرجع (الحالة، الجسم).
Future<({int status, String body})> _hwFetch(
  HttpClient c,
  String url, {
  String? referer,
  String? postBody,
}) async {
  final req = postBody == null
      ? await c.getUrl(Uri.parse(url))
      : await c.postUrl(Uri.parse(url));
  req.persistentConnection = false; // Connection: close
  if (referer != null) req.headers.set(HttpHeaders.refererHeader, referer);
  if (postBody != null) {
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/x-www-form-urlencoded',
    );
    final bb = utf8.encode(postBody);
    req.headers.contentLength = bb.length;
    req.add(bb);
  }
  final resp = await req.close().timeout(_timeout);
  // بعض خوادم هواوي ONT تُغلق الاتصال قبل إتمام الجسم ("Connection closed while
  // receiving data"). نجمع البايتات المستلمة ونتسامح مع الإغلاق المبكر بدل رمي
  // استثناء يُلغي كل ما وصل — فسطر البيانات (new stOpticInfo) قرب البداية (~8%).
  final chunks = <int>[];
  try {
    await for (final part in resp) {
      chunks.addAll(part);
    }
  } catch (_) {
    // احتفظ بما وصل قبل الإغلاق المبكر.
  }
  return (status: resp.statusCode, body: utf8.decode(chunks, allowMalformed: true));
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

/// يستخرج توكن CSRF (onttoken) من صفحة دخول هواوي. متين تجاه ترتيب الخصائص:
/// يلتقط أي وسم <input ...onttoken...> ثم value منه بأي ترتيب، ثم صيغة JS
/// (var onttoken='...' / onttoken:"..."). التوكن سلسلة سداسية ٣٢ حرفاً عادةً.
String _huaweiToken(String page) {
  // 1) أي وسم إدخال يحوي onttoken (name أو id) → استخرج value منه مهما كان ترتيبها.
  for (final tag
      in RegExp(r'<input[^>]*onttoken[^>]*>', caseSensitive: false)
          .allMatches(page)) {
    final v = RegExp(r'''value\s*=\s*["']([^"']*)["']''', caseSensitive: false)
        .firstMatch(tag.group(0)!);
    final t = v?.group(1)?.trim() ?? '';
    if (t.isNotEmpty) return t;
  }
  // 2) إصدار GetRandCnt: function GetRandCnt(){ return "HEX"; } — نلتقط أول سلسلة
  //    hex بعد تعريف الدالة (التوكن مضمّن ثابتاً في JS، لا طلب خادم).
  final grDef = RegExp(
          r'''function\s+GetRandCnt[\s\S]{0,200}?["']([0-9a-fA-F]{16,64})["']''',
          caseSensitive: false)
      .firstMatch(page);
  if (grDef != null) return grDef.group(1)!.trim();
  // 3) صيغة JavaScript: onttoken = '...' / g_cnt = '...' (قيمة سداسية/أبجدرقمية).
  final js = RegExp(
          r'''(?:onttoken|g_?rand\w*|g_?cnt|randcnt)["']?\s*[:=]\s*["']([0-9A-Za-z+/=_-]{16,64})["']''',
          caseSensitive: false)
      .firstMatch(page);
  if (js != null) return js.group(1)!.trim();
  return '';
}

/// تشخيص صفحة / : آلية الدخول الحقيقية — مصدر cnt (GetRandCount؟)، تشفير كلمة
/// المرور، وجود كوكي/Language — لكتابة منطق الدخول الصحيح لهذا الإصدار.
String _huaweiHomeDiag(String home) {
  final low = home.toLowerCase();
  final hasForm = RegExp(
          r'''(name|id)\s*=\s*["']?(UserName|Username|txt_Username|PassWord|Password|txt_Password)''',
          caseSensitive: false)
      .hasMatch(home);
  // مقتطف حول أول ظهور لأي من الكلمات المفتاحية (بالترتيب) لفهم مصدر cnt.
  String ctx(List<String> needles, int span) {
    for (final n in needles) {
      final i = low.indexOf(n.toLowerCase());
      if (i >= 0) {
        return home
            .substring(i.clamp(0, home.length), (i + span).clamp(0, home.length))
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
      }
    }
    return '∅';
  }

  // تعريف دالة GetRandCnt (حيث يُضمَّن التوكن الثابت) — الأهم لضبط الاستخراج.
  final defI = low.indexOf('function getrandcnt');
  final grDef = defI < 0
      ? '∅'
      : home
          .substring(defI.clamp(0, home.length), (defI + 95).clamp(0, home.length))
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
  final extracted = _huaweiToken(home);
  return 'form=${hasForm ? 'نعم' : 'لا'} tokextract=${extracted.length}'
      '\ngrDef:«$grDef»'
      '\ncnt:«${ctx(const ['var cnt', 'getrandcnt'], 55)}»';
}

/// يقرأ القدرة الضوئية من راوتر هواوي فايبر (ONT، HG8xxx/EchoLife):
/// GET صفحة الدخول لسحب التوكن → POST /login.cgi (الباسورد base64 + التوكن) →
/// GET opticinfo.asp وتحليله. جلسة هواوي مربوطة بالعنوان (بلا كوكي). يجرّب http
/// ثم https. يعمل على أندرويد/سطح المكتب فقط.
Future<DeviceLiveResult> fetchHuaweiLive({
  required String host,
  required String username,
  required String password,
}) async {
  // راوتر هواوي فايبر (ONT) كثيراً ما يخدم TLS على المنفذ 80، فنجرّب
  // https://host:80 أولاً ثم http العادي ثم https/443 (انظر huaweiBaseUrls).
  final trail = <String>[]; // أثر تشخيصي لكل رابط (يُعرض عند الفشل).
  var reached = false; // اتّصل برابط واحد على الأقل بلا استثناء.
  for (final base in huaweiBaseUrls(host)) {
    final tag = base.replaceFirst(RegExp(r'^https?://'), '');
    final client = HttpClient()..connectionTimeout = _timeout;
    client.badCertificateCallback = (cert, hh, p) => true;
    client.userAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)';
    var step = 'فتح';
    try {
      // 1) صفحة الدخول → توكن.
      step = 'صفحة /';
      final home = await _hwFetch(client, '$base/');
      reached = true;
      var token = _huaweiToken(home.body);
      var tokSrc = token.isEmpty ? '-' : 'صفحة';
      // احتياط فقط: بعض الإصدارات (النادرة) تجلب التوكن عبر GetRandToken. لا نستخدم
      // GetRandCount فهو عدّاد لا توكن (ثبت أنه يُفشل الدخول).
      if (token.isEmpty) {
        for (final tp in const [
          '/asp/GetRandToken.asp',
          '/html/ssmp/common/GetRandToken.asp',
        ]) {
          try {
            final r = await _hwFetch(client, '$base$tp');
            final cand =
                r.body.replaceAll(RegExp(r'''[\s﻿"']'''), '').trim();
            if (RegExp(r'^[0-9a-fA-F]{16,64}$').hasMatch(cand)) {
              token = cand;
              tokSrc = tp;
              break;
            }
          } catch (_) {
            // جرّب المصدر التالي.
          }
        }
      }

      // 2) تسجيل الدخول (الباسورد base64، نموذج urlencoded، Connection: close).
      step = 'دخول';
      final loginBody = 'UserName=${Uri.encodeQueryComponent(username)}'
          '&PassWord=${Uri.encodeQueryComponent(base64Encode(utf8.encode(password)))}'
          '&x.X_HW_Token=${Uri.encodeQueryComponent(token)}';
      final login = await _hwFetch(client, '$base/login.cgi',
          referer: '$base/', postBody: loginBody);
      // نجاح الدخول في هواوي = ردّ «Waiting» يحوّل إلى index.asp.
      final loginMark = login.body.contains('index.asp')
          ? 'index'
          : _looksLikeHuaweiLogin(login.body)
              ? 'LOGIN'
              : '?';

      // 3) القدرة الضوئية (الأساسية لراوتر الفايبر).
      step = 'قدرة';
      final optic =
          await _hwFetch(client, '$base/html/amp/opticinfo/opticinfo.asp');
      var m = parseHuaweiOptic(optic.body);
      final opticHasData = optic.body.contains('stOpticInfo');
      final opticIsLogin = _looksLikeHuaweiLogin(optic.body);

      // 4) الأجهزة المتصلة (إضافية — لا تُفشل القراءة الأساسية).
      var devCount = 0;
      try {
        final rc = await _hwFetch(
            client, '$base/html/bbsp/common/GetLanUserDevInfo.asp');
        final clients = parseHuaweiClients(rc.body);
        devCount = clients.length;
        if (clients.isNotEmpty) m = m.copyWith(clients: clients);
      } catch (_) {
        // تجاهل — تبقى القياسات الأساسية.
      }

      // 5) اسم البث (SSID) (إضافي — لا يُفشل القراءة).
      try {
        final rw =
            await _hwFetch(client, '$base/html/amp/wlanbasic/WlanBasic.asp');
        final ssid = parseHuaweiSsid(rw.body);
        if (ssid != null && ssid.isNotEmpty) m = m.copyWith(essid: ssid);
      } catch (_) {
        // تجاهل.
      }

      if (m.hasAnyValue) {
        return DeviceLiveResult(online: true, metrics: m);
      }
      // فشلت القراءة على هذا الرابط — سجّل السبب (الأطوال + تشخيص صفحة الدخول:
      // هل فيها نموذج دخول ومنطقة التوكن) لحسم صيغة التوكن، وجرّب التالي.
      trail.add('[$tag] /=${home.status}(ط${home.body.length}) '
          'tok=${token.length}/$tokSrc '
          'login=${login.status}(ط${login.body.length})→$loginMark '
          'optic=${optic.status}(ط${optic.body.length}) '
          'data=${opticHasData ? 'نعم' : 'لا'}'
          '${opticIsLogin ? '(دخول)' : ''} dev=$devCount'
          '\nصفحة:${_huaweiHomeDiag(home.body)}');
    } catch (e) {
      trail.add('[$tag] فشل عند «$step»: ${_short(e)}');
    } finally {
      client.close(force: true);
    }
  }
  if (!reached) {
    return const DeviceLiveResult(
      online: false,
      error:
          'تعذّر الوصول للجهاز. تأكد أنك على شبكة الشركة أو VPN وأن العنوان صحيح.',
    );
  }
  // وصلنا للجهاز لكن لم نقرأ بيانات — غالباً فشل الدخول. نعرض التشخيص.
  return DeviceLiveResult(
    online: true,
    error: 'تعذّر قراءة التفاصيل (تشخيص):\n${trail.join('\n')}',
  );
}

/// هل يبدو هذا الـHTML صفحةَ دخول هواوي (نموذج اسم مستخدم/كلمة مرور)؟
bool _looksLikeHuaweiLogin(String html) {
  final h = html.toLowerCase();
  return h.contains('name="username"') ||
      h.contains('name="password"') ||
      h.contains("name='username'") ||
      h.contains('login.cgi') && h.contains('type="password"');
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
