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

  test('DeviceLiveResult carries online and error', () {
    const r = DeviceLiveResult(online: true, latencyMs: 12);
    expect(r.online, isTrue);
    expect(r.latencyMs, 12);
    const e = DeviceLiveResult(online: false, error: 'فشل');
    expect(e.error, 'فشل');
  });
}
