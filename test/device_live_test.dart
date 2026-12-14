import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/device_live.dart';

void main() {
  test('parseAirMaxStatus maps airMAX wireless fields', () {
    final m = parseAirMaxStatus({
      'wireless': {
        'ccq': 980,
        'signal': -56,
        'noisef': -94,
        'rssi': 40,
        'txrate': 130,
        'rxrate': 144,
        'essid': 'LINK1',
        'distance': 3200,
      },
    });
    expect(m.ccqPercent, 98);
    expect(m.signalDbm, -56);
    expect(m.noiseDbm, -94);
    expect(m.rssi, 40);
    expect(m.txRateMbps, 130);
    expect(m.rxRateMbps, 144);
    expect(m.distanceKm, 3.2);
    expect(m.essid, 'LINK1');
    expect(m.hasAnyValue, isTrue);
    expect(m.fetchedAt, greaterThan(0));
  });

  test('parseAirMaxStatus tolerates missing fields and string numbers', () {
    final empty = parseAirMaxStatus({});
    expect(empty.ccqPercent, isNull);
    expect(empty.hasAnyValue, isFalse);

    final s = parseAirMaxStatus({
      'wireless': {'signal': '-60 dBm', 'noise': '-95'},
    });
    expect(s.signalDbm, -60);
    expect(s.noiseDbm, -95);
  });

  test('parseMikrotikRegistration maps RouterOS registration fields', () {
    final m = parseMikrotikRegistration([
      {
        'signal-strength': '-56@6Mbps',
        'tx-ccq': '95',
        'signal-to-noise': '38',
        'tx-rate': '130Mbps',
        'rx-rate': '144Mbps',
        'ssid': 'LINK1',
      },
    ]);
    expect(m.signalDbm, -56);
    expect(m.ccqPercent, 95); // نسبة جاهزة، بلا قسمة على 10.
    expect(m.noiseDbm, -94); // الإشارة − SNR.
    expect(m.txRateMbps, 130);
    expect(m.rxRateMbps, 144);
    expect(m.essid, 'LINK1');
    expect(m.hasAnyValue, isTrue);
  });

  test('parseMikrotikRegistration tolerates empty/invalid input', () {
    expect(parseMikrotikRegistration([]).hasAnyValue, isFalse);
    expect(parseMikrotikRegistration(null).hasAnyValue, isFalse);
    expect(parseMikrotikRegistration('x').fetchedAt, greaterThan(0));
  });

  test('parseMikrotikSystem maps resource + health + interfaces + rates', () {
    final sys = parseMikrotikSystem(
      resource: {
        'board-name': 'RB4011iGS+',
        'version': '7.19.4 (stable)',
        'cpu-load': '7',
        'uptime': '13m11s',
        'free-memory': '985280512',
        'total-memory': '1073741824',
      },
      health: [
        {'name': 'voltage', 'type': 'V', 'value': '24.5'},
        {'name': 'temperature', 'type': 'C', 'value': '29'},
      ],
      interfaces: [
        {'name': 'ether5', 'type': 'ether', 'running': 'true', 'disabled': 'false'},
        {'name': 'ether1', 'type': 'ether', 'running': 'false', 'disabled': 'false'},
      ],
      rates: {
        'ether5': [
          {'rx-bits-per-second': '5576', 'tx-bits-per-second': '5392'},
        ],
      },
    );
    expect(sys.boardName, 'RB4011iGS+');
    expect(sys.version, '7.19.4 (stable)');
    expect(sys.cpuLoadPct, 7);
    expect(sys.uptime, '13m11s');
    expect(sys.voltage, 24.5);
    expect(sys.memUsedPct, closeTo(8.24, 0.5));
    expect(sys.interfaces.length, 2);
    final e5 = sys.interfaces.firstWhere((i) => i.name == 'ether5');
    expect(e5.running, isTrue);
    expect(e5.rxBps, 5576);
    expect(e5.txBps, 5392);
    expect(mikrotikTemperature([
      {'name': 'temperature', 'value': '29'},
    ]), 29);
  });

  test('parseMikrotikArp maps reachable neighbors as online clients', () {
    final cs = parseMikrotikArp([
      {
        'address': '10.63.2.50',
        'mac-address': '84:7B:EB:03:2C:5C',
        'complete': 'true',
        'invalid': 'false',
        'disabled': 'false',
      },
      {
        'address': '10.63.2.9',
        'mac-address': '00:11:22:33:44:55',
        'complete': 'false',
      },
    ]);
    expect(cs.length, 2);
    expect(cs[0].ip, '10.63.2.50');
    expect(cs[0].mac, '84:7B:EB:03:2C:5C');
    expect(cs[0].online, isTrue);
    expect(cs[1].online, isFalse);
    expect(parseMikrotikArp(null), isEmpty);
  });

  test('parseMikrotikRegistrationClients maps wireless clients (radio-name)', () {
    final cs = parseMikrotikRegistrationClients([
      {
        'interface': 'wlan1',
        'radio-name': '340@hameed',
        'mac-address': 'F4:92:BF:F6:EF:C8',
        'signal-strength': '-58@6Mbps',
      },
      {'mac-address': '78:8A:20:CA:32:85'},
    ]);
    expect(cs.length, 2);
    expect(cs[0].name, '340@hameed');
    expect(cs[0].mac, 'F4:92:BF:F6:EF:C8');
    expect(cs[0].wifi, isTrue);
    expect(cs[0].online, isTrue);
    expect(cs[1].name, '78:8A:20:CA:32:85'); // بلا radio-name → MAC.
    expect(parseMikrotikRegistrationClients(null), isEmpty);
  });

  test('mergeClientsByMac dedups and fills IP from ARP for wireless client', () {
    final reg = parseMikrotikRegistrationClients([
      {'radio-name': 'cpe-A', 'mac-address': 'AA:BB:CC:00:11:22'},
    ]);
    final arp = parseMikrotikArp([
      {'address': '10.0.0.9', 'mac-address': 'aa:bb:cc:00:11:22', 'complete': 'true'},
      {'address': '10.0.0.10', 'mac-address': 'DD:EE:FF:00:11:22', 'complete': 'true'},
    ]);
    final merged = mergeClientsByMac(reg, arp);
    expect(merged.length, 2); // العميل اللاسلكي اندمج مع ARP.
    final a = merged.firstWhere((c) => c.mac.toUpperCase() == 'AA:BB:CC:00:11:22');
    expect(a.name, 'cpe-A'); // اسم التسجيل مُفضّل.
    expect(a.ip, '10.0.0.9'); // IP من ARP.
    expect(a.wifi, isTrue);
  });

  test('parseMikrotikWireless maps config + monitor (noise/ccq)', () {
    final w = parseMikrotikWireless([
      {
        '.id': '*1',
        'name': 'wlan1',
        'ssid': 'google2@07731163883',
        'radio-name': 'google=912',
        'mode': 'ap-bridge',
        'band': '5ghz-a',
        'channel-width': '20mhz',
        'frequency': '5280',
        'rate-set': 'configured',
        'supported-rates-a/g': '18Mbps,36Mbps',
        'tx-power-mode': 'default',
      },
    ], monitors: {
      'wlan1': [
        {'status': 'running-ap', 'noise-floor': '-100', 'overall-tx-ccq': '97', 'registered-clients': '5'},
      ],
    });
    expect(w.length, 1);
    final x = w.first;
    expect(x.interfaceName, 'wlan1');
    expect(x.id, '*1');
    expect(x.ssid, 'google2@07731163883');
    expect(x.frequency, '5280');
    expect(x.band, '5ghz-a');
    expect(x.channelWidth, '20mhz');
    expect(x.supportedRates, ['18Mbps', '36Mbps']);
    expect(x.noiseFloorDbm, -100);
    expect(x.overallCcq, 97);
    expect(x.registeredClients, 5);
    expect(x.status, 'running-ap');
  });

  test('parseMikrotikRegistrationClients includes signal/ccq/rate', () {
    final cs = parseMikrotikRegistrationClients([
      {'radio-name': '340@hameed', 'mac-address': 'F4:92:BF:F6:EF:C8', 'signal-strength': '-59@6Mbps', 'tx-ccq': '100', 'tx-rate': '36Mbps'},
    ]);
    expect(cs.first.signalDbm, -59);
    expect(cs.first.ccq, 100);
    expect(cs.first.txRate, '36Mbps');
  });

  test('parseMimosaDashboard maps signalmeter + connection fields', () {
    final m = parseMimosaDashboard({
      'realtime': {
        'signalmeter': {
          'noise': '-84.196',
          'get_phy': 'noise=-81.19&rssi_0=-54.9&rssi_1=-48.0&rssi_2=-inf'
              '&rssi_3=-inf&rssi_average=-47.1&tx_phy_rate=130&rx_phy_rate=144',
        },
        'connection': {'SSID': 'ham', 'distance': '1500', 'connected': '1'},
      },
    });
    expect(m.signalDbm, -47.1);
    expect(m.noiseDbm, -84.196);
    expect(m.txRateMbps, 130);
    expect(m.rxRateMbps, 144);
    expect(m.essid, 'ham');
    expect(m.distanceKm, 1.5);
    expect(m.ccqPercent, isNull); // Mimosa بلا CCQ.
    expect(m.hasAnyValue, isTrue);
  });

  test('parseMimosaDashboard falls back to strongest rssi, tolerates empty', () {
    final m = parseMimosaDashboard({
      'realtime': {
        'signalmeter': {
          'get_phy': 'rssi_0=-54.9&rssi_1=-48.0&rssi_2=-inf',
        },
      },
    });
    expect(m.signalDbm, -48.0); // أقوى قيمة محدودة، مع تجاهل -inf.

    expect(parseMimosaDashboard({}).hasAnyValue, isFalse);
    expect(parseMimosaDashboard({}).fetchedAt, greaterThan(0));
  });

  test('parseHuaweiOptic decodes stOpticInfo optical power (fiber ONT)', () {
    // سطر حقيقي من opticinfo.asp مع ترميز \xNN.
    const html =
        r'''var opticInfos = new Array(new stOpticInfo("InternetGatewayDevice.X_HW_DEBUG.AMP.Optic","\x202\x2e12","\x2d20\x2e13","3307","37","11","\x2d\x2d","\x2d\x2d","HUAWEI\x20","1748Y5077605G","171230","1310","1490","20","0"),null);''';
    final m = parseHuaweiOptic(html);
    expect(m.txPowerDbm, 2.12);
    expect(m.rxPowerDbm, -20.13);
    expect(m.temperatureC, 37);
    expect(m.losAlarm, isFalse); // "0" = لا فقدان إشارة.
    expect(m.hasAnyValue, isTrue);
  });

  test('parseHuaweiOptic flags LOS and tolerates missing page', () {
    const los =
        r'''new stOpticInfo("d","\x2d\x2d","\x2d25\x2e0","3300","40","10","--","--","HUAWEI","SN","1","1310","1490","20","1")''';
    final m = parseHuaweiOptic(los);
    expect(m.rxPowerDbm, -25.0);
    expect(m.txPowerDbm, isNull); // "--" غير متوفّر.
    expect(m.losAlarm, isTrue); // "1" = فقدان إشارة.

    final none = parseHuaweiOptic('<html>no optic here</html>');
    expect(none.hasAnyValue, isFalse);
    expect(none.fetchedAt, greaterThan(0));
  });

  test('parseHuaweiSsid reads SSID from stWlan (4th arg) and skips template', () {
    // قالب فارغ أولاً ثم الصف الحقيقي — يجب تخطّي الفارغ وإرجاع «B».
    const html =
        r'''var cur = new stWlan('','','','',1,32,1,'','','','','','','','');'''
        r'''var Wlans = new Array(new stWlan("InternetGatewayDevice\x2eLANDevice\x2e1\x2eWLANConfiguration\x2e1","ath0","1","B","1","32","1","WPAand11i","None","None"),null);''';
    expect(parseHuaweiSsid(html), 'B');
    expect(parseHuaweiSsid('<html>no wlan</html>'), isNull);
  });

  test('parseHuaweiClients reads connected devices (USERDevice)', () {
    // تعريف الدالة (بلا new) يجب تجاهله؛ صفّان: Offline و Online.
    const html =
        r'''function USERDevice(Domain,IpAddr,MacAddr,Port,IpType,DevType,DevStatus,PortType,Time,HostName,IPv4Enabled,IPv6Enabled,DeviceType){}'''
        r'''var UserDevinfo = new Array('''
        r'''new USERDevice("d.1","192\x2e168\x2e100\x2e2","30\x3aa2\x3ac2\x3adf\x3ad3\x3a5e","SSID0","DHCP","T","Offline","WIFI","5\x3a56","HONOR\x5f9X\x2d84","1","1","0"),'''
        r'''new USERDevice("d.2","192\x2e168\x2e100\x2e9","a4\x3a4e\x3a31\x3a4e\x3a95\x3a2c","LAN","DHCP","T","Online","LAN","1","","1","1","0"),null);''';
    final list = parseHuaweiClients(html);
    expect(list.length, 2);
    expect(list[0].name, 'HONOR_9X-84');
    expect(list[0].ip, '192.168.100.2');
    expect(list[0].mac, '30:a2:c2:df:d3:5e');
    expect(list[0].online, isFalse);
    expect(list[0].wifi, isTrue);
    // الصف الثاني بلا HostName → يرجع للـ IP كاسم، سلكي ومتصل.
    expect(list[1].name, '192.168.100.9');
    expect(list[1].online, isTrue);
    expect(list[1].wifi, isFalse);
    expect(parseHuaweiClients('<html>none</html>'), isEmpty);
  });

  test('huaweiBaseUrls tries TLS-on-80 first for a bare host', () {
    // راوتر هواوي فايبر يخدم TLS على المنفذ 80، فيجب تجربته أولاً.
    expect(huaweiBaseUrls('100.74.16.39'), [
      'https://100.74.16.39:80',
      'http://100.74.16.39',
      'https://100.74.16.39',
    ]);
    // يزيل المخطّط والمسار من الإدخال.
    expect(huaweiBaseUrls('https://100.74.16.39/'), [
      'https://100.74.16.39:80',
      'http://100.74.16.39',
      'https://100.74.16.39',
    ]);
    // منفذ صريح يُحترم بالمخطَّطين فقط.
    expect(huaweiBaseUrls('192.168.1.1:8080'), [
      'https://192.168.1.1:8080',
      'http://192.168.1.1:8080',
    ]);
    expect(huaweiBaseUrls('  '), isEmpty);
  });

  test('DeviceLiveResult carries online and error', () {
    const r = DeviceLiveResult(online: true, latencyMs: 12);
    expect(r.online, isTrue);
    expect(r.latencyMs, 12);
    const e = DeviceLiveResult(online: false, error: 'فشل');
    expect(e.error, 'فشل');
  });

  // ===== airMAX (Ubiquiti airOS XM) — بيانات NanoStation M2 حقيقية =====
  final airStatus = {
    'host': {
      'uptime': 48268,
      'fwversion': 'v6.3.24',
      'devmodel': 'NanoStation M2 ',
      'totalram': 30220288,
      'freeram': 4812800,
      'cpuload': 84.0,
    },
    'wireless': {
      'mode': 'ap',
      'essid': 'Hamwdy',
      'channel': 12,
      'frequency': '2467 MHz',
      'opmode': '11nght20',
      'txpower': 25,
      'chanbw': 20,
      'noisef': -90,
      'ccq': 921,
      'count': 4,
      'devname': 'ath0',
    },
  };
  final airIflist = {
    'interfaces': [
      {'ifname': 'ath0', 'status': [{'plugged': 1, 'speed': 130}]},
      {'ifname': 'br0', 'status': [{'plugged': 1, 'speed': 0}]},
      {'ifname': 'eth0', 'status': [{'plugged': 1, 'speed': 10, 'duplex': 1}]},
      {'ifname': 'eth1', 'status': [{'plugged': 0, 'speed': 0}]},
    ],
  };
  final airSta = [
    {'mac': '74:3F:C2:3D:2A:99', 'name': '', 'lastip': '192.168.1.55',
     'tx': 117.0, 'rx': 52.0, 'signal': -49, 'ccq': 72, 'uptime': 12330},
  ];

  test('parseAirMaxSystem reads board/version/cpu/mem + one wireless card', () {
    final sys = parseAirMaxSystem(airStatus, iflist: airIflist);
    expect(sys.boardName, 'NanoStation M2');
    expect(sys.version, 'v6.3.24');
    expect(sys.cpuLoadPct, 84.0);
    expect(sys.memTotal, 30220288);
    expect(sys.uptime, '13h 24m'); // 48268s ≈ 13h 24m
    expect(sys.wireless, hasLength(1));
  });

  test('parseAirMaxWireless maps frequency/channel/width/ccq/txpower', () {
    final w = parseAirMaxWireless(airStatus);
    expect(w.interfaceName, 'ath0');
    expect(w.ssid, 'Hamwdy');
    expect(w.mode, 'ap');
    expect(w.frequency, '2467');
    expect(w.band, 'قناة 12');
    expect(w.channelWidth, '20MHz');
    expect(w.overallCcq, closeTo(92.1, 0.01)); // 921/10
    expect(w.txPower, '25 dBm');
    expect(w.registeredClients, 4);
    expect(w.editable, isTrue); // تغيير التردّد مدعوم (setUbiquitiWireless)
  });

  test('parseAirMaxPorts returns only physical eth* ports', () {
    final ports = parseAirMaxPorts(airIflist);
    expect(ports.map((p) => p.name), ['eth0', 'eth1']);
    expect(ports[0].running, isTrue);
    expect(ports[0].linkRate, '10Mbps');
    expect(ports[1].running, isFalse);
    expect(ports[1].linkRate, isNull);
  });

  test('parseAirMaxStations maps signal/ccq/rates, falls back to IP for name', () {
    final cs = parseAirMaxStations(airSta);
    expect(cs, hasLength(1));
    expect(cs[0].name, '192.168.1.55'); // name فارغ → IP
    expect(cs[0].mac, '74:3F:C2:3D:2A:99');
    expect(cs[0].online, isTrue);
    expect(cs[0].wifi, isTrue);
    expect(cs[0].signalDbm, -49);
    expect(cs[0].ccq, 72);
    expect(cs[0].txRate, '117Mbps');
    expect(cs[0].rxRate, '52Mbps');
  });

  // صفحة عقود DHCP الحقيقية من leases.cgi (NanoStation M2).
  const airLeases = '<table class="listhead sortable"><tr>'
      '<th>MAC Address </th><th>IP Address </th>'
      '<th>Remaining Lease </th><th>Host Name </th></tr>'
      '<tr><td class="str">74:3F:C2:3D:2A:99</td><td class="str">192.168.1.55</td>'
      '<td class="str">00:07:26</td><td class="str">Galaxy-A02&nbsp;</td></tr>'
      '<tr><td class="str">10:02:B5:CE:F7:C5</td><td class="str">192.168.1.42</td>'
      '<td class="str">00:07:11</td><td class="str">Hamwdy&nbsp;</td></tr></table>';

  test('parseAirMaxLeases indexes by IP and MAC with remaining', () {
    final l = parseAirMaxLeases(airLeases);
    expect(l.byMac['74:3F:C2:3D:2A:99']!.name, 'Galaxy-A02');
    expect(l.byMac['74:3F:C2:3D:2A:99']!.remaining, '00:07:26');
    expect(l.byIp['192.168.1.55']!.name, 'Galaxy-A02'); // المطابقة بالـIP
    expect(l.byIp['192.168.1.42']!.name, 'Hamwdy');
    expect(l.byMac, hasLength(2)); // صف الترويسة مُتجاهَل
  });

  test('parseAirMaxStations matches lease by IP when MAC differs', () {
    // MAC مختلف (تعشية/مقوّي) لكن lastip يطابق عقد Galaxy-A02 (.55).
    final cs = parseAirMaxStations(
      [
        {'mac': 'AA:BB:CC:DD:EE:FF', 'name': '', 'lastip': '192.168.1.55',
         'signal': -50},
      ],
      leases: parseAirMaxLeases(airLeases),
    );
    expect(cs[0].name, 'Galaxy-A02');
    expect(cs[0].leaseRemaining, '00:07:26');
  });

  test('parseAirMaxLeases tolerates empty/garbage input', () {
    expect(parseAirMaxLeases(null).byMac, isEmpty);
    expect(parseAirMaxLeases('').byIp, isEmpty);
    expect(parseAirMaxLeases('<html><body>no table</body></html>').byMac,
        isEmpty);
  });

  test('parseAirMaxStations prefers DHCP host name + lease remaining', () {
    final cs = parseAirMaxStations(airSta,
        leases: parseAirMaxLeases(airLeases));
    expect(cs, hasLength(1));
    expect(cs[0].name, 'Galaxy-A02'); // اسم DHCP بدل الـIP
    expect(cs[0].ip, '192.168.1.55');
    expect(cs[0].signalDbm, -49);
    expect(cs[0].leaseRemaining, '00:07:26');
  });

  test('parseAirMaxWan reads PPPoE WAN IP + type', () {
    final json = {
      'host': {'netrole': 'router'},
      'services': {'dhcpc': 0, 'dhcpd': 1, 'pppoe': 1},
    };
    final iflist = {
      'interfaces': [
        {'ifname': 'ath0', 'ipv4': {'addr': '192.168.1.30'}}, // LAN — يُتجاهَل
        {'ifname': 'ppp0', 'ipv4': {'addr': '100.65.34.97'}}, // WAN
      ],
    };
    final wan = parseAirMaxWan(json, iflist);
    expect(wan.type, 'PPPoE');
    expect(wan.ip, '100.65.34.97');
  });

  test('parseAirMaxWan returns nothing for a bridge (no WAN service)', () {
    final wan = parseAirMaxWan({'services': {'pppoe': 0, 'dhcpc': 0}}, null);
    expect(wan.type, isNull);
    expect(wan.ip, isNull);
  });

  test('parseAirMaxStatus attaches router + clients + DHCP names', () {
    final m = parseAirMaxStatus(airStatus,
        iflist: airIflist, sta: airSta, leases: airLeases);
    expect(m.essid, 'Hamwdy');
    expect(m.ccqPercent, closeTo(92.1, 0.01));
    expect(m.router, isNotNull);
    expect(m.router!.interfaces, hasLength(2));
    expect(m.clients, hasLength(1));
    expect(m.clients![0].name, 'Galaxy-A02');
    expect(m.hasAnyValue, isTrue);
  });

  // ===== Tenda (خادم GoAhead goform) — بيانات راوتر حقيقي V12.02.01.73 =====
  final tendaHome = {
    'systemInfo': {
      'wanType': 'pppoe',
      'statusWanIP': '100.65.50.69',
      'lanIP': '192.168.0.1',
      'softVersion': 'V12.02.01.73_multi',
      'wanConnectTime': '398419',
    },
    'wifiBasicCfg': {
      'wifiHideSSID': 'false',
      'wifiSSID': 'Jafer',
      'wifiSecurityMode': 'wpa&wpa2',
      'wifiPwd': '10101010',
    },
    'wifiEn': {'wifiEn': 'true'},
    'onlineList': [
      {
        'qosListHostname': 'Unknown',
        'qosListIP': '192.168.0.100',
        'qosListConnectType': 'wifi',
        'qosListMac': 'c0:d2:f3:dd:4f:76',
        'qosListDownSpeed': '13.00',
        'qosListUpSpeed': '8.00',
      },
      {
        'qosListHostname': 'TL-WR845N',
        'qosListIP': '192.168.0.101',
        'qosListConnectType': 'wires',
        'qosListMac': 'a8:6e:84:9a:80:23',
        'qosListDownSpeed': '0.00',
        'qosListUpSpeed': '0.00',
      },
    ],
  };

  test('parseTendaClients maps name/type/speed, Unknown falls back to IP', () {
    final cs = parseTendaClients(tendaHome['onlineList']);
    expect(cs, hasLength(2));
    expect(cs[0].name, '192.168.0.100'); // Unknown → IP
    expect(cs[0].wifi, isTrue);
    expect(cs[0].rxRate, '13 KB/s');
    expect(cs[1].name, 'TL-WR845N');
    expect(cs[1].wifi, isFalse); // wires = سلكي
  });

  test('parseTendaHome builds system + WAN + wireless + clients', () {
    final m = parseTendaHome(tendaHome);
    expect(m.essid, 'Jafer');
    expect(m.router, isNotNull);
    expect(m.router!.boardName, 'Tenda');
    expect(m.router!.version, 'V12.02.01.73_multi');
    expect(m.router!.wanType, 'PPPOE');
    expect(m.router!.wanIp, '100.65.50.69');
    expect(m.router!.wireless, hasLength(1));
    expect(m.router!.wireless[0].ssid, 'Jafer');
    expect(m.clients, hasLength(2));
    expect(m.hasAnyValue, isTrue);
  });

  group('huaweiPasswordRejected (تفادي قفل التخمين)', () {
    const loginPage =
        "<script>function GetRandCnt() { return '3f2a9c'; }</script>";

    test('صفحة دخول هواوي حقيقية + ردّ login.cgi بلا sid = كلمة مرور مرفوضة', () {
      expect(
          huaweiPasswordRejected(
              loginPage: loginPage, loginStatus: 200, gotSid: false),
          isTrue);
    });

    test('النجاح (sid) ليس رفضاً', () {
      expect(
          huaweiPasswordRejected(
              loginPage: loginPage, loginStatus: 200, gotSid: true),
          isFalse);
    });

    test('صفحة ليست صفحة دخول هواوي (بلا رمز cnt) → جرّب الرابط التالي', () {
      expect(
          huaweiPasswordRejected(
              loginPage: '<html>redirect</html>',
              loginStatus: 200,
              gotSid: false),
          isFalse);
    });

    test('لا ردّ من login.cgi (status 0) ليس رفضاً', () {
      expect(
          huaweiPasswordRejected(
              loginPage: loginPage, loginStatus: 0, gotSid: false),
          isFalse);
    });
  });
}
