import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:untitled/earthlink_mobile_service.dart';

// قيم وهمية فقط.
http.Response _json(Object body) =>
    http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});

Map<String, dynamic> _user(int i) => {'userID': 'u$i@zox', 'fullName': 'مشترك $i', 'accountName': 'Turbo'};

EarthlinkMobileService _svc(http.Client client) =>
    EarthlinkMobileService(username: 'agent@x', password: 'secret', client: client);

void main() {
  test('الخادم يعيد 4 في الصفحة: يكمل حتى العدد الكلي ويبدأ بعد آخر مشترك', () async {
    final starts = <String>[];
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/token')) {
        return _json({'access_token': 'FAKE.a.b', 'expires_in': 3599});
      }
      if (req.url.path.endsWith('/user/all')) {
        final start = int.parse(req.bodyFields['StartIndex']!);
        starts.add('$start');
        final items = [for (var i = start; i < start + 4 && i < 10; i++) _user(i)];
        return _json({
          'value': {'totalCount': 10, 'itemsList': items},
          'isSuccessful': true,
        });
      }
      return http.Response('not found', 404);
    });
    final users = await _svc(client).fetchAllSubscribers();
    expect(users.length, 10);
    expect(starts, ['0', '4', '8']);
    final report = EarthlinkMobileService.lastFetch!;
    expect(report.fetched, 10);
    expect(report.total, 10);
    expect(report.pages, 3);
    expect(EarthlinkMobileService.fetchReportText(), 'تمت المزامنة: جُلب 10 من أصل 10 حسب إيرثلنك (3 صفحات)');
  });

  test('مشترك بلا معرّف يُتجاهل ويُذكر في الرسالة', () async {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/token')) {
        return _json({'access_token': 'FAKE.a.b', 'expires_in': 3599});
      }
      return _json({
        'value': {
          'totalCount': 3,
          'itemsList': [
            _user(1),
            {'fullName': 'بلا معرّف'},
            _user(2),
          ],
        },
        'isSuccessful': true,
      });
    });
    final users = await _svc(client).fetchAllSubscribers();
    expect(users.map((u) => u.userId), ['u1@zox', 'u2@zox']);
    expect(EarthlinkMobileService.lastFetch!.skipped, 1);
    expect(EarthlinkMobileService.fetchReportText(), contains('وتُجوهل 1 بلا معرّف'));
  });

  test('خادم يتجاهل رقم البداية: يتوقف بلا حلقة لا نهائية', () async {
    var calls = 0;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/token')) {
        return _json({'access_token': 'FAKE.a.b', 'expires_in': 3599});
      }
      calls++;
      return _json({
        'value': {'totalCount': 200, 'itemsList': [_user(1), _user(2), _user(3), _user(4)]},
        'isSuccessful': true,
      });
    });
    final users = await _svc(client).fetchAllSubscribers();
    expect(users.length, 4);
    expect(calls, 2);
    expect(EarthlinkMobileService.fetchReportText(), contains('جُلب 4 من أصل 200'));
  });
}
