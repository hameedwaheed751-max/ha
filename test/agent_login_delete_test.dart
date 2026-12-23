import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:untitled/services/agent_login_delete_client.dart';
import 'package:untitled/services/login_help.dart';

AgentLoginDeleteClient _client(
  http.Response Function(http.Request) respond, {
  List<http.Request>? seen,
  String? token = 'tok',
}) => AgentLoginDeleteClient(
  gatewayUrl: 'https://gw.test/',
  token: () async => token,
  client: MockClient((request) async {
    seen?.add(request);
    return respond(request);
  }),
);

void main() {
  group('AgentLoginDeleteClient', () {
    test('يرسل DELETE للمسار الصحيح بتوكن المدير', () async {
      final seen = <http.Request>[];
      final outcome = await _client(
        (_) => http.Response('{"success":true}', 200),
        seen: seen,
      ).deleteLogin('agent1');
      expect(outcome, AgentLoginDeleteOutcome.deleted);
      expect(seen.single.method, 'DELETE');
      expect(
        seen.single.url.toString(),
        'https://gw.test/api/v1/admin/agents/agent1/login',
      );
      expect(seen.single.headers['Authorization'], 'Bearer tok');
    });

    test('بيانات الوكيل ما زالت موجودة', () async {
      final outcome = await _client(
        (_) => http.Response('{"error":"agent_data_exists"}', 409),
      ).deleteLogin('agent1');
      expect(outcome, AgentLoginDeleteOutcome.dataStillExists);
    });

    test('خطأ الخادم أو انقطاع الشبكة فشل لا استثناء', () async {
      expect(
        await _client((_) => http.Response('', 502)).deleteLogin('a'),
        AgentLoginDeleteOutcome.failed,
      );
      expect(
        await _client((_) => throw http.ClientException('x')).deleteLogin('a'),
        AgentLoginDeleteOutcome.failed,
      );
    });

    test('بلا توكن لا يرسل شيئاً', () async {
      final seen = <http.Request>[];
      final outcome = await _client(
        (_) => http.Response('', 200),
        seen: seen,
        token: null,
      ).deleteLogin('a');
      expect(outcome, AgentLoginDeleteOutcome.failed);
      expect(seen, isEmpty);
    });

    test('معرف غير صالح لا يرسل', () async {
      final seen = <http.Request>[];
      await _client((_) => http.Response('', 200), seen: seen)
          .deleteLogin('a/b');
      expect(seen, isEmpty);
    });
  });

  test('رابط واتساب الدعم بالرقم الدولي ورسالة جاهزة', () {
    final uri = supportWhatsappUri();
    expect(uri.host, 'wa.me');
    expect(uri.path, '/9647731163883');
    expect(uri.queryParameters['text'], contains('وكيل نت'));
  });
}
