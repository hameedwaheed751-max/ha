import '../models/network_device.dart';

/// نتيجة قراءة مباشرة لجهاز من داخل التطبيق (أندرويد، على شبكة الشركة/VPN).
class DeviceLiveResult {
  const DeviceLiveResult({
    required this.online,
    this.latencyMs,
    this.metrics,
    this.error,
  });

  final bool online;
  final int? latencyMs;
  final NetworkDeviceMetrics? metrics;

  /// رسالة خطأ للعرض (دخول فاشل، تعذّر وصول…) أو null.
  final String? error;
}

double? _d(Object? v) {
  if (v is num) return v.toDouble();
  final m = RegExp(r'-?\d+(\.\d+)?').firstMatch('${v ?? ''}');
  return m == null ? null : double.tryParse(m.group(0)!);
}

/// يحوّل JSON من status.cgi (Ubiquiti/airMAX) إلى [NetworkDeviceMetrics].
/// التحليل دفاعي لأن أسماء الحقول تختلف بين الإصدارات.
NetworkDeviceMetrics parseAirMaxStatus(
  Map<dynamic, dynamic> json, {
  Object? iflist,
  Object? sta,
  String? leases,
}) {
  final w = json['wireless'] is Map
      ? json['wireless'] as Map<dynamic, dynamic>
      : const {};
  final ccq = _d(w['ccq']); // 0..1000 في airMAX.
  final dist = _d(w['distance']);
  final essid = w['essid'] is String ? (w['essid'] as String).trim() : null;
  final clients = parseAirMaxStations(sta, leases: parseAirMaxLeases(leases));
  final sys = parseAirMaxSystem(json, iflist: iflist);
  final hasSys = sys.boardName != null ||
      sys.version != null ||
      sys.cpuLoadPct != null ||
      sys.memTotal != null ||
      sys.interfaces.isNotEmpty ||
      sys.wireless.any(
          (x) => x.ssid != null || x.frequency != null || x.mode != null);
  return NetworkDeviceMetrics(
    ccqPercent: ccq == null ? null : ccq / 10,
    signalDbm: _d(w['signal']),
    noiseDbm: _d(w['noisef'] ?? w['noise']),
    rssi: _d(w['rssi']),
    txRateMbps: _d(w['txrate'] ?? w['tx_rate']),
    rxRateMbps: _d(w['rxrate'] ?? w['rx_rate']),
    essid: (essid != null && essid.isNotEmpty) ? essid : null,
    distanceKm: dist == null ? null : dist / 1000,
    clients: clients.isEmpty ? null : clients,
    router: hasSys ? sys : null,
    fetchedAt: DateTime.now().millisecondsSinceEpoch,
  );
}

/// يبني معلومات نظام airOS (اللوحة/الإصدار/المعالج/الذاكرة/التشغيل) + بطاقة
/// اللاسلكي الواحدة + منافذ الإيثرنت من `status.cgi` و`iflist.cgi`.
RouterSystemInfo parseAirMaxSystem(Map<dynamic, dynamic> json, {Object? iflist}) {
  final h = json['host'] is Map ? json['host'] as Map : const {};
  final up = _d(h['uptime']);
  final wan = parseAirMaxWan(json, iflist);
  return RouterSystemInfo(
    boardName: _str(h['devmodel'])?.trim() ?? _str(h['hostname']),
    version: _str(h['fwversion']),
    cpuLoadPct: _d(h['cpuload']),
    uptime: up == null ? null : _fmtUptime(up.round()),
    memFree: _int(h['freeram']),
    memTotal: _int(h['totalram']),
    wanIp: wan.ip,
    wanType: wan.type,
    interfaces: parseAirMaxPorts(iflist),
    wireless: [parseAirMaxWireless(json)],
  );
}

/// يستخرج معلومات وصلة WAN من airOS: النوع من `status.cgi` services
/// (pppoe/dhcpc)، والـIP العام من `iflist.cgi` (واجهة ppp0 وإلا أي واجهة
/// غير محلّية تحمل IP عاماً). يرجع (null,null) للأجهزة الجسرية (bridge).
({String? ip, String? type}) parseAirMaxWan(
  Map<dynamic, dynamic> json,
  Object? iflist,
) {
  final svc = json['services'] is Map ? json['services'] as Map : const {};
  final isPppoe = (_int(svc['pppoe']) ?? 0) == 1;
  final isDhcpc = (_int(svc['dhcpc']) ?? 0) == 1;
  final type = isPppoe ? 'PPPoE' : (isDhcpc ? 'DHCP' : null);
  if (type == null) return (ip: null, type: null); // جسر: لا WAN
  // الـIP العام: ppp0 أولاً (PPPoE)، وإلا أول واجهة WAN سلكية (eth*) تحمل
  // عنواناً صالحاً. نتجاهّل lo/br والواجهات اللاسلكية (ath/wifi/wlan) = جهة LAN.
  final root = iflist is Map ? iflist['interfaces'] : iflist;
  final list = root is List ? root : const [];
  String? pick;
  for (final e in list) {
    if (e is! Map) continue;
    final name = _str(e['ifname']) ?? '';
    final ipv4 = e['ipv4'] is Map ? e['ipv4'] as Map : null;
    final addr = ipv4 == null ? null : _str(ipv4['addr']);
    if (addr == null || addr.isEmpty || addr == '0.0.0.0') continue;
    if (name == 'ppp0') return (ip: addr, type: type);
    if (name.startsWith('eth')) pick ??= addr;
  }
  return (ip: pick, type: type);
}

/// بطاقة اللاسلكي الواحدة في airMAX: التردّد/القناة/الوضع/النويز/CCQ/قوة الإرسال.
RouterWireless parseAirMaxWireless(Map<dynamic, dynamic> json) {
  final w = json['wireless'] is Map ? json['wireless'] as Map : const {};
  final ccq = _d(w['ccq']); // 0..1000
  final chan = _int(w['channel']);
  // frequency يأتي كنص «2467 MHz» → نأخذ الرقم فقط.
  final freq = _d(w['frequency'])?.round();
  final cw = _int(w['chanbw'] ?? w['chwidth']);
  return RouterWireless(
    interfaceName: _str(w['devname']) ?? 'ath0',
    ssid: _str(w['essid']),
    mode: _str(w['mode']),
    channelWidth: cw == null ? null : '${cw}MHz',
    frequency: freq?.toString(),
    band: chan == null ? null : 'قناة $chan',
    noiseFloorDbm: _d(w['noisef'] ?? w['noise']),
    overallCcq: ccq == null ? null : ccq / 10,
    txPower: _d(w['txpower']) == null ? null : '${_d(w['txpower'])!.round()} dBm',
    registeredClients: _int(w['count']),
    status: _str(w['opmode']),
    editable: true, // تغيير التردّد/القناة مدعوم حيّاً (setUbiquitiWireless).
  );
}

/// يحوّل `iflist.cgi` إلى قائمة منافذ الإيثرنت الفيزيائية (eth*) فقط.
List<RouterInterface> parseAirMaxPorts(Object? iflist) {
  final root = iflist is Map ? iflist['interfaces'] : iflist;
  final list = root is List ? root : const [];
  final out = <RouterInterface>[];
  for (final e in list) {
    if (e is! Map) continue;
    final name = _str(e['ifname']) ?? '';
    if (!name.startsWith('eth')) continue; // منافذ سلكية فقط
    final st = e['status'] is List && (e['status'] as List).isNotEmpty
        ? (e['status'] as List).first
        : null;
    final plugged = st is Map ? (_int(st['plugged']) ?? 0) == 1 : false;
    final speed = st is Map ? _int(st['speed']) : null;
    out.add(RouterInterface(
      name: name,
      type: 'ether',
      running: plugged,
      linkRate: (plugged && speed != null && speed > 0) ? '${speed}Mbps' : null,
    ));
  }
  return out;
}

/// يحوّل `sta.cgi` (قائمة المحطّات المتصلة بنقطة airMAX) إلى [ConnectedClient].
/// عقد DHCP واحد: اسم المضيف + المدة المتبقية (نص خام مثل «00:07:26»).
typedef DhcpLease = ({String name, String? remaining});

/// فهرسا عقود DHCP: بالـIP وبالـMAC. المطابقة بالـIP أوثق لأن MAC في
/// `sta.cgi` قد يختلف عن MAC في `leases.cgi` (تعشية MAC بالهواتف، أو مقوّي
/// يعيد كتابة العنوان)، بينما `lastip` يطابق عنوان العقد دائماً.
typedef AirMaxLeases = ({
  Map<String, DhcpLease> byIp,
  Map<String, DhcpLease> byMac,
});

const AirMaxLeases _emptyLeases = (byIp: {}, byMac: {});

/// يحوّل `sta.cgi` (قائمة المحطّات المتصلة بنقطة airMAX) إلى [ConnectedClient].
List<ConnectedClient> parseAirMaxStations(
  Object? sta, {
  AirMaxLeases leases = _emptyLeases,
}) {
  final list = sta is List
      ? sta
      : (sta is Map && sta['sta'] is List ? sta['sta'] as List : const []);
  final out = <ConnectedClient>[];
  for (final e in list) {
    if (e is! Map) continue;
    final mac = _str(e['mac']) ?? '';
    final ip = _str(e['lastip']) ?? '';
    final nm = _str(e['name']);
    // المطابقة بالـIP أولاً (أوثق) ثم بالـMAC احتياطياً.
    final lease = leases.byIp[ip] ?? leases.byMac[mac.toUpperCase()];
    final host = lease?.name;
    final tx = _d(e['tx']);
    final rx = _d(e['rx']);
    final up = _d(e['uptime']);
    final stats = e['stats'] is Map ? e['stats'] as Map : const {};
    out.add(ConnectedClient(
      // الأولوية: اسم DHCP (اسم المضيف) ← اسم الجهاز ← الـIP ← الـMAC.
      name: (host != null && host.isNotEmpty)
          ? host
          : (nm != null && nm.isNotEmpty)
              ? nm
              : (ip.isNotEmpty ? ip : mac),
      ip: ip,
      mac: mac,
      online: true,
      wifi: true,
      signalDbm: _d(e['signal']),
      ccq: _d(e['ccq']),
      txRate: tx == null ? null : '${tx.round()}Mbps',
      rxRate: rx == null ? null : '${rx.round()}Mbps',
      uptime: up == null ? null : _fmtUptime(up.round()),
      leaseRemaining: lease?.remaining,
      rxBytes: _int(stats['rx_bytes']),
      txBytes: _int(stats['tx_bytes']),
    ));
  }
  return out;
}

/// يحلّل صفحة عقود DHCP (`leases.cgi` في airOS) → خريطة MAC (أحرف كبيرة) ←
/// (اسم المضيف + المدة المتبقية). أعمدة الجدول: MAC / IP / المدة المتبقية /
/// اسم المضيف. التحليل متسامح: يلتقط الصفوف عبر خلايا `<td>…</td>` ويتجاهل
/// الترويسة وأي صف بأقل من أربع خلايا.
AirMaxLeases parseAirMaxLeases(String? html) {
  final byIp = <String, DhcpLease>{};
  final byMac = <String, DhcpLease>{};
  if (html == null || html.isEmpty) return (byIp: byIp, byMac: byMac);
  final rowRe = RegExp(r'<tr\b[^>]*>(.*?)</tr>',
      caseSensitive: false, dotAll: true);
  final cellRe = RegExp(r'<td\b[^>]*>(.*?)</td>',
      caseSensitive: false, dotAll: true);
  final macRe = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');
  final ipRe = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
  for (final row in rowRe.allMatches(html)) {
    final cells = cellRe
        .allMatches(row.group(1) ?? '')
        .map((m) => _stripHtml(m.group(1) ?? ''))
        .toList();
    if (cells.length < 4) continue;
    final mac = cells[0];
    final ip = cells[1];
    final remaining = cells[2];
    final host = cells[3];
    if (!macRe.hasMatch(mac)) continue;
    if (host.isEmpty) continue;
    final lease = (name: host, remaining: remaining.isEmpty ? null : remaining);
    byMac[mac.toUpperCase()] = lease;
    if (ipRe.hasMatch(ip)) byIp[ip] = lease;
  }
  return (byIp: byIp, byMac: byMac);
}

/// يزيل الوسوم ويفكّ كيانات HTML الشائعة ويقلّم المسافات/`&nbsp;`.
String _stripHtml(String s) {
  var t = s.replaceAll(RegExp(r'<[^>]*>'), '');
  t = t
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
  return t.trim();
}

/// يصيغ ثوانٍ إلى «Xd Yh Zm» مختصر.
String _fmtUptime(int seconds) {
  final d = seconds ~/ 86400;
  final h = (seconds % 86400) ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final parts = <String>[
    if (d > 0) '${d}d',
    if (h > 0) '${h}h',
    if (m > 0 || (d == 0 && h == 0)) '${m}m',
  ];
  return parts.join(' ');
}

/// يحوّل مدخلة من جدول تسجيل MikroTik (REST: interface/wireless/registration-table)
/// إلى [NetworkDeviceMetrics]. يأخذ أول مدخلة (الطرف المقابل للنقطة-لنقطة).
/// CCQ في MikroTik نسبة مئوية جاهزة (0..100)، والنويز = الإشارة − SNR.
NetworkDeviceMetrics parseMikrotikRegistration(Object? json) {
  final list = json is List
      ? json
      : json is Map
          ? [json]
          : const [];
  final entry = list.isNotEmpty && list.first is Map
      ? list.first as Map
      : const {};
  final signal = _d(entry['signal-strength'] ?? entry['signal']);
  final snr = _d(entry['signal-to-noise']);
  final ccq = _d(entry['tx-ccq'] ?? entry['rx-ccq']);
  return NetworkDeviceMetrics(
    ccqPercent: ccq, // نسبة جاهزة، بلا قسمة.
    signalDbm: signal,
    noiseDbm: (signal != null && snr != null) ? signal - snr : null,
    txRateMbps: _d(entry['tx-rate']),
    rxRateMbps: _d(entry['rx-rate']),
    essid: entry['ssid'] is String && (entry['ssid'] as String).trim().isNotEmpty
        ? (entry['ssid'] as String).trim()
        : null,
    fetchedAt: DateTime.now().millisecondsSinceEpoch,
  );
}

int? _int(Object? v) {
  final d = _d(v);
  return d?.round();
}

/// يبني [RouterSystemInfo] من ردود REST لمايكروتك:
/// [resource] = /rest/system/resource، [health] = /rest/system/health (قائمة
/// name/value)، [interfaces] = /rest/interface، و[rates] خريطة اسم‑المنفذ →
/// ردّ monitor-traffic للسرعة الحيّة.
RouterSystemInfo parseMikrotikSystem({
  required Object? resource,
  Object? health,
  Object? interfaces,
  Map<String, Object?> rates = const {},
  Object? wirelessConfig,
  Map<String, Object?> wirelessMonitors = const {},
}) {
  final res = resource is Map ? resource : const {};
  return RouterSystemInfo(
    boardName: _str(res['board-name']),
    version: _str(res['version']),
    cpuLoadPct: _d(res['cpu-load']),
    uptime: _str(res['uptime']),
    memFree: _int(res['free-memory']),
    memTotal: _int(res['total-memory']),
    voltage: _healthValue(health, 'voltage'),
    interfaces: parseMikrotikInterfaces(interfaces, rates: rates),
    wireless: parseMikrotikWireless(wirelessConfig, monitors: wirelessMonitors),
  );
}

/// حرارة النظام من /rest/system/health (قائمة {name,value}) — بالدرجة المئوية.
double? mikrotikTemperature(Object? health) => _healthValue(health, 'temperature');

double? _healthValue(Object? health, String name) {
  // v7: قائمة {name,value}. v6 (عبر API): خريطة واحدة {voltage,temperature}.
  if (health is List) {
    for (final e in health) {
      if (e is Map && '${e['name']}'.trim() == name) return _d(e['value']);
    }
    return null;
  }
  if (health is Map) return _d(health[name]);
  return null;
}

String? _str(Object? v) {
  final s = '${v ?? ''}'.trim();
  return s.isEmpty ? null : s;
}

bool _truthy(Object? v) => v == true || '${v ?? ''}'.trim().toLowerCase() == 'true';

// ======================= Tenda (خادم GoAhead، goform JSON) =======================
// مؤكّد حيّاً على راوتر Tenda PPPoE (فِرموير V12.02.01.73، 2026-12-13). القراءة من
// `getHomePageInfo?modules=systemInfo,wifiBasicCfg,wifiEn,lanCfg,onlineList`.

/// يحوّل ردّ Tenda `getHomePageInfo` المدموج إلى [NetworkDeviceMetrics]
/// (نظام + WAN + بطاقة لاسلكي + الأجهزة المتصلة).
NetworkDeviceMetrics parseTendaHome(Map<dynamic, dynamic> json) {
  final sys = json['systemInfo'] is Map ? json['systemInfo'] as Map : const {};
  final wifi =
      json['wifiBasicCfg'] is Map ? json['wifiBasicCfg'] as Map : const {};
  final wifiEn = json['wifiEn'] is Map ? json['wifiEn'] as Map : const {};
  final clients = parseTendaClients(json['onlineList']);

  final wanType = _str(sys['wanType']);
  final wanUp = _d(sys['wanConnectTime']);
  final wireless = <RouterWireless>[];
  final ssid = _str(wifi['wifiSSID']);
  if (ssid != null || wifi.isNotEmpty || wifiEn.isNotEmpty) {
    wireless.add(RouterWireless(
      interfaceName: 'wifi',
      ssid: ssid,
      status: _truthy(wifiEn['wifiEn']) ? 'مفعّل' : 'معطّل',
      mode: _str(wifi['wifiSecurityMode']),
    ));
  }

  final hasSys = _str(sys['softVersion']) != null ||
      _str(sys['statusWanIP']) != null ||
      wanType != null ||
      wireless.isNotEmpty;
  final sysInfo = RouterSystemInfo(
    boardName: 'Tenda',
    version: _str(sys['softVersion']),
    uptime: wanUp == null ? null : _fmtUptime(wanUp.round()),
    wanIp: _str(sys['statusWanIP']),
    wanType: wanType?.toUpperCase(),
    wireless: wireless,
  );

  return NetworkDeviceMetrics(
    essid: ssid,
    clients: clients.isEmpty ? null : clients,
    router: hasSys ? sysInfo : null,
    fetchedAt: DateTime.now().millisecondsSinceEpoch,
  );
}

/// يحوّل `onlineList` (أجهزة Tenda المتصلة) إلى [ConnectedClient].
/// الاسم من qosListHostname (إن كان «Unknown» يرجع للـIP)، النوع wifi/wires،
/// والسرعة الحيّة (KB/s) من qosListDownSpeed/UpSpeed.
List<ConnectedClient> parseTendaClients(Object? onlineList) {
  final list = onlineList is List ? onlineList : const [];
  final out = <ConnectedClient>[];
  for (final e in list) {
    if (e is! Map) continue;
    final name = _str(e['qosListHostname']);
    final ip = _str(e['qosListIP']) ?? '';
    final mac = _str(e['qosListMac']) ?? '';
    final type = _str(e['qosListConnectType'])?.toLowerCase() ?? '';
    final down = _d(e['qosListDownSpeed']);
    final up = _d(e['qosListUpSpeed']);
    final isUnknown = name == null || name.toLowerCase() == 'unknown';
    out.add(ConnectedClient(
      name: !isUnknown ? name : (ip.isNotEmpty ? ip : mac),
      ip: ip,
      mac: mac,
      online: true,
      wifi: type.startsWith('wifi'),
      rxRate: down == null ? null : '${down.toStringAsFixed(0)} KB/s',
      txRate: up == null ? null : '${up.toStringAsFixed(0)} KB/s',
    ));
  }
  return out;
}

/// يحوّل /rest/interface إلى قائمة [RouterInterface]. [rates] (اختياري) خريطة
/// اسم‑المنفذ → ردّ monitor-traffic لإضافة السرعة الحيّة.
List<RouterInterface> parseMikrotikInterfaces(
  Object? json, {
  Map<String, Object?> rates = const {},
}) {
  final list = json is List ? json : const [];
  final out = <RouterInterface>[];
  for (final e in list) {
    if (e is! Map) continue;
    final name = _str(e['name']) ?? '';
    if (name.isEmpty) continue;
    final rate = rates[name];
    final rateMap = rate is List && rate.isNotEmpty && rate.first is Map
        ? rate.first as Map
        : (rate is Map ? rate : const {});
    out.add(RouterInterface(
      name: name,
      type: _str(e['type']) ?? '',
      running: _truthy(e['running']),
      disabled: _truthy(e['disabled']),
      rxBps: _d(rateMap['rx-bits-per-second']),
      txBps: _d(rateMap['tx-bits-per-second']),
    ));
  }
  return out;
}

/// يحوّل /rest/ip/arp إلى قائمة أجهزة متصلة (IP/MAC). المكتملة الوصول = متصلة.
List<ConnectedClient> parseMikrotikArp(Object? json) {
  final list = json is List ? json : const [];
  final out = <ConnectedClient>[];
  for (final e in list) {
    if (e is! Map) continue;
    final ip = _str(e['address']) ?? '';
    final mac = _str(e['mac-address']) ?? '';
    if (ip.isEmpty && mac.isEmpty) continue;
    final reachable = _truthy(e['complete']) &&
        !_truthy(e['invalid']) &&
        !_truthy(e['disabled']);
    out.add(ConnectedClient(
      name: ip.isEmpty ? mac : ip,
      ip: ip,
      mac: mac,
      online: reachable,
    ));
  }
  return out;
}

/// يحوّل جدول التسجيل اللاسلكي (MikroTik) إلى أجهزة متصلة: لأجهزة البث/السكتر،
/// العملاء المستلِمون هنا لا في ARP. الاسم = radio-name (ودّي) وإلا MAC.
/// يعمل مع API (/interface/wireless/registration-table) وREST (wireless/wifi).
List<ConnectedClient> parseMikrotikRegistrationClients(Object? json) {
  final list = json is List ? json : const [];
  final out = <ConnectedClient>[];
  for (final e in list) {
    if (e is! Map) continue;
    final mac = _str(e['mac-address']) ?? '';
    final radio = _str(e['radio-name'] ?? e['comment']) ?? '';
    final lastIp = _str(e['last-ip']) ?? '';
    if (mac.isEmpty && radio.isEmpty && lastIp.isEmpty) continue;
    out.add(ConnectedClient(
      name: radio.isNotEmpty ? radio : (lastIp.isNotEmpty ? lastIp : mac),
      ip: lastIp,
      mac: mac,
      wifi: true,
      online: true,
      signalDbm: _d(e['signal-strength']),
      ccq: _d(e['tx-ccq'] ?? e['rx-ccq']),
      txRate: _str(e['tx-rate']),
      rxRate: _str(e['rx-rate']),
      uptime: _str(e['uptime']),
    ));
  }
  return out;
}

/// يفصل نص قائمة ريتات («18Mbps,36Mbps») إلى عناصر.
List<String> _rateList(Object? v) {
  final s = _str(v);
  if (s == null) return const [];
  return s.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
}

/// يبني بطاقات اللاسلكي من /interface/wireless (config) + خرائط monitor حسب الاسم.
/// [monitors] = اسم‑المنفذ → ردّ /interface/wireless/monitor once.
List<RouterWireless> parseMikrotikWireless(
  Object? config, {
  Map<String, Object?> monitors = const {},
}) {
  final list = config is List ? config : const [];
  final out = <RouterWireless>[];
  for (final e in list) {
    if (e is! Map) continue;
    final name = _str(e['name']) ?? _str(e['default-name']) ?? '';
    if (name.isEmpty) continue;
    final mon = monitors[name];
    final m = mon is List && mon.isNotEmpty && mon.first is Map
        ? mon.first as Map
        : (mon is Map ? mon : const {});
    out.add(RouterWireless(
      interfaceName: name,
      id: _str(e['.id']) ?? '',
      ssid: _str(e['ssid']),
      radioName: _str(e['radio-name']),
      mode: _str(e['mode']),
      band: _str(e['band']),
      channelWidth: _str(e['channel-width']),
      frequency: _str(e['frequency']),
      rateSet: _str(e['rate-set']),
      supportedRates: _rateList(e['supported-rates-a/g'] ?? e['supported-rates']),
      basicRates: _rateList(e['basic-rates-a/g'] ?? e['basic-rates']),
      noiseFloorDbm: _d(m['noise-floor']),
      overallCcq: _d(m['overall-tx-ccq']),
      txPower: _str(e['tx-power']) ?? _str(e['tx-power-mode']),
      registeredClients: _int(m['registered-clients']),
      status: _str(m['status']),
      editable: true,
    ));
  }
  return out;
}

/// يدمج قائمتي أجهزة متصلة بإزالة التكرار حسب MAC. [primary] أولوية الاسم،
/// و[secondary] يكمّل الحقول الناقصة (مثل IP من ARP لعميل لاسلكي).
List<ConnectedClient> mergeClientsByMac(
  List<ConnectedClient> primary,
  List<ConnectedClient> secondary,
) {
  final byMac = <String, ConnectedClient>{};
  final noMac = <ConnectedClient>[];
  void add(ConnectedClient c) {
    final key = c.mac.trim().toUpperCase();
    if (key.isEmpty) {
      noMac.add(c);
      return;
    }
    final ex = byMac[key];
    if (ex == null) {
      byMac[key] = c;
      return;
    }
    byMac[key] = ConnectedClient(
      name: ex.name.isNotEmpty ? ex.name : c.name,
      ip: ex.ip.isNotEmpty ? ex.ip : c.ip,
      mac: ex.mac,
      wifi: ex.wifi || c.wifi,
      online: ex.online || c.online,
    );
  }

  for (final c in primary) {
    add(c);
  }
  for (final c in secondary) {
    add(c);
  }
  return [...byMac.values, ...noMac];
}

/// يفكّك نص querystring (key=value&key=value) إلى خريطة. يُستعمَل لحقل get_phy
/// في لوحة Mimosa.
Map<String, String> _parseQuery(Object? v) {
  final out = <String, String>{};
  final s = v is String ? v : '';
  for (final part in s.split('&')) {
    if (part.isEmpty) continue;
    final i = part.indexOf('=');
    if (i <= 0) continue;
    out[part.substring(0, i)] = part.substring(i + 1);
  }
  return out;
}

/// أكبر قيمة محدودة (تتجاهل nan/-inf) من قائمة — لاختيار أقوى rssi عند غياب
/// المتوسط.
double? _maxFinite(List<Object?> values) {
  double? best;
  for (final v in values) {
    final d = _d(v);
    if (d != null && (best == null || d > best)) best = d;
  }
  return best;
}

/// يحوّل رد لوحة Mimosa (/cgi/dashboard.php) إلى [NetworkDeviceMetrics].
/// الإشارة والمعدلات داخل نص `realtime.signalmeter.get_phy`، والنويز في
/// `signalmeter.noise`، والـ SSID/المسافة في `realtime.connection`.
/// Mimosa لا يوفّر قيمة CCQ.
NetworkDeviceMetrics parseMimosaDashboard(Map<dynamic, dynamic> json) {
  final realtime =
      json['realtime'] is Map ? json['realtime'] as Map<dynamic, dynamic> : const {};
  final sm = realtime['signalmeter'] is Map
      ? realtime['signalmeter'] as Map<dynamic, dynamic>
      : const {};
  final conn = realtime['connection'] is Map
      ? realtime['connection'] as Map<dynamic, dynamic>
      : const {};
  final phy = _parseQuery(sm['get_phy']);

  final signal = _d(phy['rssi_average']) ??
      _maxFinite([phy['rssi_0'], phy['rssi_1'], phy['rssi_2'], phy['rssi_3']]);
  final dist = _d(conn['distance']); // بالمتر.
  final essid = conn['SSID'] is String ? (conn['SSID'] as String).trim() : null;

  return NetworkDeviceMetrics(
    ccqPercent: null, // غير متوفّر في Mimosa.
    signalDbm: signal,
    noiseDbm: _d(sm['noise'] ?? phy['noise']),
    txRateMbps: _d(phy['tx_phy_rate']),
    rxRateMbps: _d(phy['rx_phy_rate']),
    essid: (essid != null && essid.isNotEmpty) ? essid : null,
    distanceKm: dist == null ? null : dist / 1000,
    fetchedAt: DateTime.now().millisecondsSinceEpoch,
  );
}

/// يفكّك تهريبات \xNN في نصوص هواوي (مثل "\x202\x2e12" = " 2.12").
String _decodeHwEscapes(String s) => s.replaceAllMapped(
      RegExp(r'\\x([0-9A-Fa-f]{2})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );

/// يحوّل صفحة Huawei (opticinfo.asp — ONT فايبر) إلى [NetworkDeviceMetrics].
/// البيانات مُضمَّنة كاستدعاء `new stOpticInfo(domain, Tx, Rx, voltage,
/// temperature, bias, …, LosStatus)` والقيم مُرمّزة بـ \xNN. لا إشارة لاسلكية؛
/// القياس الفعلي هو القدرة الضوئية.
NetworkDeviceMetrics parseHuaweiOptic(String html) {
  final call = RegExp(r'new\s+stOpticInfo\s*\(([^)]*)\)').firstMatch(html);
  final ts = DateTime.now().millisecondsSinceEpoch;
  if (call == null) {
    return NetworkDeviceMetrics(fetchedAt: ts);
  }
  // استخرج الوسائط النصية بالترتيب.
  final args = RegExp('"([^"]*)"|\'([^\']*)\'')
      .allMatches(call.group(1)!)
      .map((m) => _decodeHwEscapes(m.group(1) ?? m.group(2) ?? '').trim())
      .toList();
  String? at(int i) => i >= 0 && i < args.length ? args[i] : null;
  // 0=domain 1=Tx 2=Rx 3=voltage(mV) 4=temp 5=bias … 14=LosStatus
  final los = at(14);
  return NetworkDeviceMetrics(
    txPowerDbm: _d(at(1)),
    rxPowerDbm: _d(at(2)),
    temperatureC: _d(at(4)),
    losAlarm: (los == null || los.isEmpty) ? null : los != '0',
    fetchedAt: ts,
  );
}

/// يقرأ الوسائط النصية المُرمّزة \xNN من استدعاء `new X("a","b",…)`.
List<String> _hwArgs(String inner) => RegExp('"([^"]*)"|\'([^\']*)\'')
    .allMatches(inner)
    .map((m) => _decodeHwEscapes(m.group(1) ?? m.group(2) ?? '').trim())
    .toList();

/// يستخرج اسم البث (SSID) من صفحة Huawei WlanBasic.asp.
/// البيانات في `new stWlan(domain, name, enable, ssid, …)` فالـ SSID هو الوسيط
/// الرابع (الفهرس 3). يرجع أول SSID غير فارغ، أو null.
String? parseHuaweiSsid(String html) {
  for (final call in RegExp(r'new\s+stWlan\s*\(([^)]*)\)').allMatches(html)) {
    final args = _hwArgs(call.group(1)!);
    if (args.length > 3 && args[3].isNotEmpty) return args[3];
  }
  return null;
}

/// يستخرج الأجهزة المتصلة من صفحة Huawei GetLanUserDevInfo.asp.
/// البيانات في `new USERDevice(Domain, IpAddr, MacAddr, Port, IpType, DevType,
/// DevStatus, PortType, Time, HostName, …)`. يتجاهل تعريف الدالة (بلا `new`).
List<ConnectedClient> parseHuaweiClients(String html) {
  final out = <ConnectedClient>[];
  for (final call in RegExp(r'new\s+USERDevice\s*\(([^)]*)\)').allMatches(html)) {
    final a = _hwArgs(call.group(1)!);
    if (a.length < 10) continue;
    final ip = a[1] == '--' ? '' : a[1];
    final mac = a[2];
    final status = a[6];
    final portType = a[7];
    var name = a[9];
    if (name.isEmpty || name == '--') {
      name = ip.isNotEmpty ? ip : (mac.isNotEmpty ? mac : 'جهاز');
    }
    out.add(ConnectedClient(
      name: name,
      ip: ip,
      mac: mac,
      online: status.toLowerCase() == 'online',
      wifi: portType.toUpperCase().contains('WIFI'),
    ));
  }
  return out;
}

/// ترتيب روابط المحاولة لراوتر هواوي فايبر (ONT). كثير من هذه الراوترات يخدم
/// TLS على المنفذ 80 (يظهر في المتصفّح كـ `https://host:80`)، لذا نجرّب
/// `https://host:80` أولاً، ثم HTTP العادي على 80، ثم HTTPS على 443.
/// إذا حدّد المستخدم منفذاً صريحاً نحترمه بالمخطَّطين فقط (https ثم http).
List<String> huaweiBaseUrls(String host) {
  final h = host
      .trim()
      .replaceFirst(RegExp(r'^https?://', caseSensitive: false), '')
      .split('/')
      .first;
  if (h.isEmpty) return const [];
  if (h.contains(':')) {
    return ['https://$h', 'http://$h'];
  }
  return ['https://$h:80', 'http://$h', 'https://$h'];
}

/// رمز الدخول المُضمَّن في صفحة دخول هواوي: `GetRandCnt(){ return '…'; }`.
final huaweiCntPattern =
    RegExp(r"GetRandCnt\(\)\s*\{\s*return\s*'([0-9a-fA-F]+)'");

/// هل رفض راوتر هواوي كلمة المرور فعلاً؟ — صفحة الدخول حقيقية (فيها رمز cnt)
/// و`login.cgi` ردّ بلا كوكي sid. عندها **نتوقّف** ولا نجرّب بقية الروابط:
/// كل رابط إضافي = محاولة فاشلة أخرى تقرّب الراوتر من قفل مكافحة التخمين.
/// أمّا إن لم تكن الصفحة صفحة دخول هواوي (تحويل/خطأ) أو لم يردّ login.cgi
/// فالرابط نفسه غير صالح ونجرّب التالي.
bool huaweiPasswordRejected({
  required String loginPage,
  required int loginStatus,
  required bool gotSid,
}) =>
    !gotSid && loginStatus > 0 && huaweiCntPattern.hasMatch(loginPage);
