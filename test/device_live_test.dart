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
}
