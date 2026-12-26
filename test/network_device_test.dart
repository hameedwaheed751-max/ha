import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models/network_device.dart';

void main() {
  group('NetworkDeviceType', () {
    test('fromKey round-trips the storage name', () {
      for (final t in NetworkDeviceType.values) {
        expect(NetworkDeviceType.fromKey(t.name), t);
      }
    });

    test('fromKey falls back to cpe for unknown/empty', () {
      expect(NetworkDeviceType.fromKey(null), NetworkDeviceType.cpe);
      expect(NetworkDeviceType.fromKey(''), NetworkDeviceType.cpe);
      expect(NetworkDeviceType.fromKey('nonsense'), NetworkDeviceType.cpe);
    });

    test('each type has a non-empty Arabic label', () {
      for (final t in NetworkDeviceType.values) {
        expect(t.label.trim(), isNotEmpty);
      }
    });
  });

  group('NetworkDevice.fromSnapshot', () {
    test('parses a full map', () {
      final d = NetworkDevice.fromSnapshot('dev1', {
        'name': 'لنك البرج',
        'type': 'link',
        'host': '10.0.0.1',
        'port': 8291,
        'note': 'المصدر الرئيسي',
        'createdAt': 100,
        'updatedAt': 200,
      });
      expect(d, isNotNull);
      expect(d!.id, 'dev1');
      expect(d.name, 'لنك البرج');
      expect(d.type, NetworkDeviceType.link);
      expect(d.host, '10.0.0.1');
      expect(d.port, 8291);
      expect(d.note, 'المصدر الرئيسي');
      expect(d.updatedAt, 200);
    });

    test('returns null when name or host missing', () {
      expect(NetworkDevice.fromSnapshot('x', {'host': '1.1.1.1'}), isNull);
      expect(NetworkDevice.fromSnapshot('x', {'name': 'جهاز'}), isNull);
      expect(NetworkDevice.fromSnapshot('x', 'not a map'), isNull);
    });

    test('accepts port as a numeric string', () {
      final d = NetworkDevice.fromSnapshot('x', {
        'name': 'جهاز',
        'host': '1.1.1.1',
        'port': '80',
      });
      expect(d!.port, 80);
    });
  });

  group('NetworkDevice.managementUrl', () {
    test('adds http:// when no scheme', () {
      const d = NetworkDevice(
        id: 'a',
        name: 'n',
        type: NetworkDeviceType.link,
        host: '192.168.1.1',
      );
      expect(d.managementUrl, 'http://192.168.1.1');
    });

    test('keeps an explicit scheme', () {
      const d = NetworkDevice(
        id: 'a',
        name: 'n',
        type: NetworkDeviceType.link,
        host: 'https://device.local',
      );
      expect(d.managementUrl, 'https://device.local');
    });
  });

  group('NetworkDevice.toMap', () {
    test('omits optional fields when empty', () {
      const d = NetworkDevice(
        id: 'a',
        name: 'جهاز',
        type: NetworkDeviceType.sector,
        host: '1.1.1.1',
      );
      final map = d.toMap();
      expect(map['type'], 'sector');
      expect(map.containsKey('port'), isFalse);
      expect(map.containsKey('note'), isFalse);
    });

    test('round-trips through fromSnapshot', () {
      const original = NetworkDevice(
        id: 'a',
        name: 'جهاز',
        type: NetworkDeviceType.cpe,
        host: '1.1.1.1',
        port: 443,
        note: 'ملاحظة',
        createdAt: 5,
        updatedAt: 9,
      );
      final restored = NetworkDevice.fromSnapshot('a', original.toMap());
      expect(restored, isNotNull);
      expect(restored!.name, original.name);
      expect(restored.type, original.type);
      expect(restored.port, original.port);
      expect(restored.note, original.note);
    });
  });

  group('NetworkDeviceVendor', () {
    test('fromKey round-trips and defaults to other', () {
      for (final v in NetworkDeviceVendor.values) {
        expect(NetworkDeviceVendor.fromKey(v.name), v);
      }
      expect(NetworkDeviceVendor.fromKey('xxx'), NetworkDeviceVendor.other);
      expect(NetworkDeviceVendor.fromKey(null), NetworkDeviceVendor.other);
    });

    test(
      'ubiquiti, mikrotik, mimosa, huawei, tplink and tenda support metrics; others not yet',
      () {
        expect(NetworkDeviceVendor.ubiquiti.supportsMetrics, isTrue);
        expect(NetworkDeviceVendor.mikrotik.supportsMetrics, isTrue);
        expect(NetworkDeviceVendor.mimosa.supportsMetrics, isTrue);
        expect(NetworkDeviceVendor.huawei.supportsMetrics, isTrue);
        expect(NetworkDeviceVendor.cisco.supportsMetrics, isFalse);
        expect(NetworkDeviceVendor.tplink.supportsMetrics, isTrue);
        expect(NetworkDeviceVendor.tenda.supportsMetrics, isTrue);
        expect(NetworkDeviceVendor.other.supportsMetrics, isFalse);
      },
    );
  });

  group('NetworkDevice vendor/credentials', () {
    test('parses vendor, username and hasPassword from snapshot', () {
      final d = NetworkDevice.fromSnapshot('d', {
        'name': 'لنك',
        'host': '1.1.1.1',
        'vendor': 'ubiquiti',
        'username': 'ubnt',
        'secretPassword': 'BASE64CIPHER',
      });
      expect(d!.vendor, NetworkDeviceVendor.ubiquiti);
      expect(d.username, 'ubnt');
      expect(d.hasPassword, isTrue);
    });

    test('hasPassword false when no secret, and toMap never leaks it', () {
      final d = NetworkDevice.fromSnapshot('d', {
        'name': 'لنك',
        'host': '1.1.1.1',
        'vendor': 'mikrotik',
        'username': 'admin',
      });
      expect(d!.hasPassword, isFalse);
      final map = d.toMap();
      expect(map['vendor'], 'mikrotik');
      expect(map['username'], 'admin');
      expect(map.containsKey('secretPassword'), isFalse);
      expect(map.containsKey('password'), isFalse);
    });
  });

  group('NetworkDeviceMetrics', () {
    test('parses metrics and computes hasAnyValue', () {
      final m = NetworkDeviceMetrics.fromSnapshot({
        'ccqPercent': 98,
        'signalDbm': -56,
        'noiseDbm': -94,
        'txRateMbps': 130,
        'fetchedAt': 123,
      });
      expect(m, isNotNull);
      expect(m!.ccqPercent, 98);
      expect(m.signalDbm, -56);
      expect(m.hasAnyValue, isTrue);
      expect(m.fetchedAt, 123);
    });

    test('carries an error and is null for non-map', () {
      final m = NetworkDeviceMetrics.fromSnapshot({'error': 'فشل الدخول'});
      expect(m!.error, 'فشل الدخول');
      expect(m.hasAnyValue, isFalse);
      expect(NetworkDeviceMetrics.fromSnapshot('x'), isNull);
    });

    test('status parses nested metrics', () {
      final s = NetworkDeviceStatus.fromSnapshot({
        'online': true,
        'metrics': {'ccqPercent': 80, 'fetchedAt': 1},
      });
      expect(s.metrics, isNotNull);
      expect(s.metrics!.ccqPercent, 80);
    });
  });

  group('NetworkDeviceStatus', () {
    test('unknown before first server check', () {
      expect(NetworkDeviceStatus.unknown.known, isFalse);
      expect(NetworkDeviceStatus.fromSnapshot(null).known, isFalse);
      expect(NetworkDeviceStatus.fromSnapshot('x').known, isFalse);
    });

    test('parses an online status', () {
      final s = NetworkDeviceStatus.fromSnapshot({
        'online': true,
        'latencyMs': 12,
        'lastCheckedAt': 1000,
        'lastChangeAt': 900,
      });
      expect(s.known, isTrue);
      expect(s.online, isTrue);
      expect(s.latencyMs, 12);
      expect(s.lastChangeAt, 900);
    });

    test('offline when online flag absent', () {
      final s = NetworkDeviceStatus.fromSnapshot({'lastCheckedAt': 1});
      expect(s.known, isTrue);
      expect(s.online, isFalse);
    });
  });

  group('arabicSince', () {
    final now = DateTime.fromMillisecondsSinceEpoch(10 * 24 * 3600 * 1000);
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;

    test('dash for non-positive', () {
      expect(arabicSince(0, now: now), '—');
    });
    test('now for under a minute', () {
      expect(arabicSince(ago(const Duration(seconds: 30)), now: now), 'الآن');
    });
    test('minutes', () {
      expect(
        arabicSince(ago(const Duration(minutes: 5)), now: now),
        contains('دقيقة'),
      );
    });
    test('hours', () {
      expect(
        arabicSince(ago(const Duration(hours: 3)), now: now),
        contains('ساعة'),
      );
    });
    test('days', () {
      expect(
        arabicSince(ago(const Duration(days: 2)), now: now),
        contains('يوم'),
      );
    });
  });
}
