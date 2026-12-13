import 'package:flutter/foundation.dart';

/// نوع جهاز الشبكة في «قائمة الأجهزة» (مراقبة أجهزة الوكيل).
enum NetworkDeviceType {
  /// لنك نقطة-لنقطة (باك-هول).
  link,

  /// سكتر / نقطة وصول تخدم منطقة.
  sector,

  /// جهاز بث/استلام (CPE) عند نقطة التوزيع أو المشترك.
  cpe;

  /// الاسم العربي المعروض للنوع.
  String get label => switch (this) {
        NetworkDeviceType.link => 'لنك',
        NetworkDeviceType.sector => 'سكتر',
        NetworkDeviceType.cpe => 'بث/استلام',
      };

  /// يحوّل مفتاح التخزين (link/sector/cpe) إلى نوع، ويرجع [cpe] عند أي قيمة
  /// غير معروفة أو فارغة كي لا يُفقد الجهاز.
  static NetworkDeviceType fromKey(Object? value) {
    final key = '${value ?? ''}'.trim();
    for (final t in NetworkDeviceType.values) {
      if (t.name == key) return t;
    }
    return NetworkDeviceType.cpe;
  }
}

/// ماركة الجهاز — تحدّد كيف يقرأ السيرفر تفاصيله (CCQ/نويز…).
enum NetworkDeviceVendor {
  ubiquiti,
  mikrotik,
  mimosa,
  cisco,
  tplink,
  huawei,
  tenda,
  other;

  String get label => switch (this) {
        NetworkDeviceVendor.ubiquiti => 'Ubiquiti / airMAX',
        NetworkDeviceVendor.mikrotik => 'MikroTik',
        NetworkDeviceVendor.mimosa => 'Mimosa',
        NetworkDeviceVendor.cisco => 'Cisco',
        NetworkDeviceVendor.tplink => 'TP-Link',
        NetworkDeviceVendor.huawei => 'Huawei',
        NetworkDeviceVendor.tenda => 'Tenda',
        NetworkDeviceVendor.other => 'أخرى',
      };

  /// true إن كان التطبيق يعرف كيف يقرأ تفاصيل هذه الماركة (CCQ/نويز…).
  /// تُفعَّل كل ماركة عند تطبيق قارئها.
  bool get supportsMetrics =>
      this == NetworkDeviceVendor.ubiquiti ||
      this == NetworkDeviceVendor.mikrotik ||
      this == NetworkDeviceVendor.mimosa ||
      this == NetworkDeviceVendor.huawei ||
      this == NetworkDeviceVendor.tplink ||
      this == NetworkDeviceVendor.tenda;

  static NetworkDeviceVendor fromKey(Object? value) {
    final key = '${value ?? ''}'.trim();
    for (final v in NetworkDeviceVendor.values) {
      if (v.name == key) return v;
    }
    return NetworkDeviceVendor.other;
  }
}

int? _toInt(Object? v) => v is int ? v : int.tryParse('${v ?? ''}'.trim());

double? _toDouble(Object? v) =>
    v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.trim());

/// جهاز شبكة يملكه الوكيل ويراقبه التطبيق. يُخزَّن تحت
/// `agents/{uid}/networkDevices/{id}` ويكتبه الوكيل. حالته الحيّة
/// (واصل/مقطوع) تُخزَّن منفصلةً في [NetworkDeviceStatus] ويكتبها السيرفر.
@immutable
class NetworkDevice {
  const NetworkDevice({
    required this.id,
    required this.name,
    required this.type,
    required this.host,
    this.vendor = NetworkDeviceVendor.other,
    this.username = '',
    this.hasPassword = false,
    this.port,
    this.note = '',
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  /// مفتاح Firebase للجهاز. فارغ لجهاز لم يُحفظ بعد.
  final String id;

  /// اسم الجهاز كما يعرضه الوكيل، مثل «لنك البرج الرئيسي».
  final String name;

  final NetworkDeviceType type;

  /// عنوان IP أو اسم المضيف الذي يُفحص وتُفتح واجهته.
  final String host;

  /// ماركة الجهاز (لقراءة التفاصيل عبر السيرفر).
  final NetworkDeviceVendor vendor;

  /// اسم مستخدم الدخول للجهاز (غير سرّي، يُخزَّن كما هو).
  final String username;

  /// هل للجهاز كلمة مرور محفوظة (مشفّرة)؟ لا تُخزَّن كلمة المرور نصّاً هنا
  /// أبداً — السيرفر وحده يفكّها.
  final bool hasPassword;

  /// منفذ فحص TCP الاحتياطي (يُستعمل إذا حجب الجهاز الـ ping). اختياري.
  final int? port;

  final String note;
  final int createdAt;
  final int updatedAt;

  /// رابط فتح واجهة الجهاز في المتصفح؛ يضيف `http://` إن لم يذكر الوكيل
  /// البروتوكول.
  String get managementUrl {
    final h = host.trim();
    if (h.startsWith('http://') || h.startsWith('https://')) return h;
    return 'http://$h';
  }

  static NetworkDevice? fromSnapshot(String key, Object? value) {
    if (value is! Map) return null;
    final name = '${value['name'] ?? ''}'.trim();
    final host = '${value['host'] ?? ''}'.trim();
    if (name.isEmpty || host.isEmpty) return null;
    return NetworkDevice(
      id: key,
      name: name,
      type: NetworkDeviceType.fromKey(value['type']),
      host: host,
      vendor: NetworkDeviceVendor.fromKey(value['vendor']),
      username: '${value['username'] ?? ''}'.trim(),
      hasPassword: '${value['secretPassword'] ?? ''}'.trim().isNotEmpty,
      port: _toInt(value['port']),
      note: '${value['note'] ?? ''}'.trim(),
      createdAt: _toInt(value['createdAt']) ?? 0,
      updatedAt: _toInt(value['updatedAt']) ?? 0,
    );
  }

  /// الحقول التي يكتبها التطبيق. لا تتضمّن كلمة المرور المشفّرة؛ تكتبها الخدمة
  /// منفصلةً عند توفّرها (كي لا تُمسح عند التعديل بلا تغيير كلمة المرور).
  Map<String, Object?> toMap() => {
        'name': name,
        'type': type.name,
        'host': host,
        'vendor': vendor.name,
        if (username.trim().isNotEmpty) 'username': username.trim(),
        if (port != null) 'port': port,
        if (note.trim().isNotEmpty) 'note': note.trim(),
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  NetworkDevice copyWith({
    String? id,
    String? name,
    NetworkDeviceType? type,
    String? host,
    NetworkDeviceVendor? vendor,
    String? username,
    bool? hasPassword,
    int? port,
    bool clearPort = false,
    String? note,
    int? createdAt,
    int? updatedAt,
  }) {
    return NetworkDevice(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      host: host ?? this.host,
      vendor: vendor ?? this.vendor,
      username: username ?? this.username,
      hasPassword: hasPassword ?? this.hasPassword,
      port: clearPort ? null : (port ?? this.port),
      note: note ?? this.note,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// الحالة الحيّة لجهاز، يكتبها السيرفر فقط تحت
/// `agents/{uid}/networkDeviceStatus/{id}`. قبل أول فحص تكون [unknown].
@immutable
class NetworkDeviceStatus {
  const NetworkDeviceStatus({
    required this.online,
    this.latencyMs,
    this.lastCheckedAt = 0,
    this.lastChangeAt = 0,
    this.known = true,
    this.metrics,
  });

  final bool online;

  /// زمن الاستجابة بالملّي ثانية لآخر فحص ناجح، أو null.
  final int? latencyMs;

  final int lastCheckedAt;

  /// لحظة آخر تحوّل بين واصل/مقطوع.
  final int lastChangeAt;

  /// false إن لم يفحص السيرفر الجهاز بعد.
  final bool known;

  /// تفاصيل لاسلكية حيّة (CCQ/نويز…) إن قرأها السيرفر، وإلا null.
  final NetworkDeviceMetrics? metrics;

  /// حالة «غير معروفة» تُعرض قبل أول فحص من السيرفر.
  static const NetworkDeviceStatus unknown =
      NetworkDeviceStatus(online: false, known: false);

  static NetworkDeviceStatus fromSnapshot(Object? value) {
    if (value is! Map) return unknown;
    return NetworkDeviceStatus(
      online: value['online'] == true,
      latencyMs: _toInt(value['latencyMs']),
      lastCheckedAt: _toInt(value['lastCheckedAt']) ?? 0,
      lastChangeAt: _toInt(value['lastChangeAt']) ?? 0,
      known: true,
      metrics: NetworkDeviceMetrics.fromSnapshot(value['metrics']),
    );
  }
}

/// جهاز متصل بالراوتر (قائمة الأجهزة المتصلة على راوترات مثل Huawei).
@immutable
class ConnectedClient {
  const ConnectedClient({
    required this.name,
    this.ip = '',
    this.mac = '',
    this.online = false,
    this.wifi = false,
    this.signalDbm,
    this.ccq,
    this.txRate,
    this.rxRate,
    this.uptime,
    this.leaseRemaining,
    this.rxBytes,
    this.txBytes,
  });

  /// اسم المضيف المعروض (HostName)، أو «—» إن لم يُعرف.
  final String name;
  final String ip;
  final String mac;

  /// متصل الآن (DevStatus == Online).
  final bool online;

  /// متصل عبر واي‑فاي (مقابل سلكي).
  final bool wifi;

  /// إشارة العميل اللاسلكي (dBm) من جدول التسجيل، أو null.
  final double? signalDbm;

  /// جودة الاتصال CCQ (0..100) للعميل اللاسلكي، أو null.
  final double? ccq;

  /// سرعة الإرسال/الاستلام كنص خام (مثل «36Mbps»)، أو null.
  final String? txRate;
  final String? rxRate;

  /// مدة اتصال العميل كنص خام RouterOS، أو null.
  final String? uptime;

  /// المدة المتبقية لعقد DHCP كنص خام (مثل «00:07:26»)، أو null.
  final String? leaseRemaining;

  /// إجمالي البايتات المستلمة/المرسلة للعميل، أو null.
  final int? rxBytes;
  final int? txBytes;
}

/// منفذ/واجهة في راوتر (MikroTik): حالته والسرعة الحيّة عليه.
@immutable
class RouterInterface {
  const RouterInterface({
    required this.name,
    this.type = '',
    this.running = false,
    this.disabled = false,
    this.rxBps,
    this.txBps,
    this.linkRate,
  });

  final String name;
  final String type; // ether / vlan / bridge ...
  final bool running;
  final bool disabled;

  /// السرعة الحيّة (بت/ثانية) — null إن لم تُقرأ.
  final double? rxBps;
  final double? txBps;

  /// سرعة الوصلة الفيزيائية (مثل «100Mbps») لمنافذ الإيثرنت، أو null.
  final String? linkRate;
}

/// بطاقة لاسلكي في MikroTik (wlan): إعدادات قابلة للتغيير + قياسات حيّة.
@immutable
class RouterWireless {
  const RouterWireless({
    required this.interfaceName,
    this.id = '',
    this.ssid,
    this.radioName,
    this.mode,
    this.band,
    this.channelWidth,
    this.frequency,
    this.rateSet,
    this.supportedRates = const [],
    this.basicRates = const [],
    this.noiseFloorDbm,
    this.overallCcq,
    this.txPower,
    this.registeredClients,
    this.status,
    this.editable = false,
  });

  final String interfaceName; // wlan1
  final String id; // ‎.id للكتابة عبر API/REST
  final String? ssid;
  final String? radioName;
  final String? mode; // ap-bridge / station ...
  final String? band; // 5ghz-a ...
  final String? channelWidth; // 20mhz ...
  final String? frequency; // ميغاهرتز كنص
  final String? rateSet; // default / configured
  final List<String> supportedRates;
  final List<String> basicRates;
  final double? noiseFloorDbm;
  final double? overallCcq; // 0..100
  final String? txPower;
  final int? registeredClients;
  final String? status; // running-ap ...

  /// هل يدعم التطبيق تغيير إعدادات هذه البطاقة حيّاً (MikroTik). UBNT: قراءة فقط حالياً.
  final bool editable;
}

/// معلومات نظام راوتر توزيع (MikroTik RouterOS): مورد النظام + المنافذ.
@immutable
class RouterSystemInfo {
  const RouterSystemInfo({
    this.boardName,
    this.version,
    this.cpuLoadPct,
    this.uptime,
    this.memFree,
    this.memTotal,
    this.voltage,
    this.wanIp,
    this.wanType,
    this.interfaces = const [],
    this.wireless = const [],
  });

  final String? boardName;
  final String? version;
  final double? cpuLoadPct; // 0..100
  final String? uptime; // نص RouterOS الخام (مثل «13m11s»)
  final int? memFree; // بايت
  final int? memTotal; // بايت
  final double? voltage; // فولت

  /// الـIP العام (WAN) للراوتر، أو null إن لم يكن راوتراً/غير معروف.
  final String? wanIp;

  /// نوع وصلة WAN (مثل «PPPoE»/«DHCP»)، أو null.
  final String? wanType;

  final List<RouterInterface> interfaces;

  /// بطاقات اللاسلكي (wlan) — فارغة لأجهزة بلا لاسلكي.
  final List<RouterWireless> wireless;

  /// نسبة الذاكرة المستخدمة 0..100، أو null إن تعذّر الحساب.
  double? get memUsedPct =>
      (memTotal != null && memTotal! > 0 && memFree != null)
          ? (memTotal! - memFree!) / memTotal! * 100
          : null;
}

/// تفاصيل لاسلكية حيّة يقرأها السيرفر من الجهاز (حالياً Ubiquiti/airMAX).
/// كل الحقول اختيارية لأن الماركات/الإصدارات تختلف.
@immutable
class NetworkDeviceMetrics {
  const NetworkDeviceMetrics({
    this.ccqPercent,
    this.signalDbm,
    this.noiseDbm,
    this.rssi,
    this.txRateMbps,
    this.rxRateMbps,
    this.essid,
    this.distanceKm,
    this.rxPowerDbm,
    this.txPowerDbm,
    this.temperatureC,
    this.losAlarm,
    this.clients,
    this.router,
    this.fetchedAt = 0,
    this.error,
  });

  final double? ccqPercent; // 0..100
  final double? signalDbm;
  final double? noiseDbm;
  final double? rssi;
  final double? txRateMbps;
  final double? rxRateMbps;
  final String? essid;
  final double? distanceKm;

  /// القدرة الضوئية المستلَمة (Rx) بالـ dBm — لأجهزة الفايبر (ONT مثل Huawei).
  final double? rxPowerDbm;

  /// القدرة الضوئية المُرسَلة (Tx) بالـ dBm — للفايبر.
  final double? txPowerDbm;

  /// حرارة الجهاز بالدرجة المئوية (للفايبر).
  final double? temperatureC;

  /// إنذار فقدان الإشارة الضوئية (Loss Of Signal): true إذا الخط مقطوع ضوئياً.
  final bool? losAlarm;

  /// الأجهزة المتصلة بالراوتر (تُقرأ حيّاً، لا تُخزَّن في Firebase)، أو null.
  final List<ConnectedClient>? clients;

  /// معلومات نظام راوتر توزيع (MikroTik): نظام + منافذ. حيّة فقط، لا تُخزَّن.
  final RouterSystemInfo? router;

  final int fetchedAt;

  /// رسالة خطأ من آخر محاولة قراءة (دخول فاشل مثلاً)، أو null عند النجاح.
  final String? error;

  bool get hasAnyValue =>
      ccqPercent != null ||
      signalDbm != null ||
      noiseDbm != null ||
      rssi != null ||
      txRateMbps != null ||
      rxRateMbps != null ||
      rxPowerDbm != null ||
      txPowerDbm != null ||
      temperatureC != null ||
      losAlarm != null ||
      (clients != null && clients!.isNotEmpty) ||
      router != null ||
      (essid != null && essid!.isNotEmpty);

  /// نسخة معدّلة؛ يُستعمل لدمج SSID والأجهزة المتصلة مع القياسات الضوئية.
  NetworkDeviceMetrics copyWith({
    String? essid,
    List<ConnectedClient>? clients,
  }) =>
      NetworkDeviceMetrics(
        ccqPercent: ccqPercent,
        signalDbm: signalDbm,
        noiseDbm: noiseDbm,
        rssi: rssi,
        txRateMbps: txRateMbps,
        rxRateMbps: rxRateMbps,
        essid: essid ?? this.essid,
        distanceKm: distanceKm,
        rxPowerDbm: rxPowerDbm,
        txPowerDbm: txPowerDbm,
        temperatureC: temperatureC,
        losAlarm: losAlarm,
        clients: clients ?? this.clients,
        router: router,
        fetchedAt: fetchedAt,
        error: error,
      );

  static NetworkDeviceMetrics? fromSnapshot(Object? value) {
    if (value is! Map) return null;
    final essid = '${value['essid'] ?? ''}'.trim();
    final error = '${value['error'] ?? ''}'.trim();
    return NetworkDeviceMetrics(
      ccqPercent: _toDouble(value['ccqPercent']),
      signalDbm: _toDouble(value['signalDbm']),
      noiseDbm: _toDouble(value['noiseDbm']),
      rssi: _toDouble(value['rssi']),
      txRateMbps: _toDouble(value['txRateMbps']),
      rxRateMbps: _toDouble(value['rxRateMbps']),
      essid: essid.isEmpty ? null : essid,
      distanceKm: _toDouble(value['distanceKm']),
      rxPowerDbm: _toDouble(value['rxPowerDbm']),
      txPowerDbm: _toDouble(value['txPowerDbm']),
      temperatureC: _toDouble(value['temperatureC']),
      losAlarm: value['losAlarm'] is bool ? value['losAlarm'] as bool : null,
      fetchedAt: _toInt(value['fetchedAt']) ?? 0,
      error: error.isEmpty ? null : error,
    );
  }
}

/// صياغة عربية مختصرة لـ «منذ…» من وقت بالملّي ثانية. [now] للاختبار.
String arabicSince(int epochMs, {DateTime? now}) {
  if (epochMs <= 0) return '—';
  final current = now ?? DateTime.now();
  final diff = current.difference(DateTime.fromMillisecondsSinceEpoch(epochMs));
  if (diff.isNegative || diff.inSeconds < 60) return 'الآن';
  if (diff.inMinutes < 60) return 'منذ ${diff.inMinutes} دقيقة';
  if (diff.inHours < 24) return 'منذ ${diff.inHours} ساعة';
  return 'منذ ${diff.inDays} يوم';
}
