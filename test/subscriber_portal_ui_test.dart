import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:untitled/screens/subscriber_portal_invite.dart';
import 'package:untitled/screens/subscriber_portal_requests_screen.dart';
import 'package:untitled/screens/subscriber_portal_support.dart';
import 'package:untitled/services/subscriber_portal_service.dart';

void main() {
  test('invite message carries the code and the office, nothing else private', () {
    final text = portalInviteMessage(
      subscriberName: ' علي ',
      officeName: 'مكتب النور',
      code: 'ABCD-EFGH',
    );
    expect(text, contains('ABCD-EFGH'));
    expect(text, contains('مكتب النور'));
    expect(text, contains('48 ساعة'));
    expect(text, contains('https://mushtarak-net.onrender.com'));
    expect(text, contains('قريباً على Google Play'));
    expect(portalInviteMessage(subscriberName: 'x', officeName: ' ', code: 'C'), contains('مكتبنا'));
  });

  test('WhatsApp numbers are normalised to the 964 form', () {
    expect(whatsappNumber('0770 123 4567'), '9647701234567');
    expect(whatsappNumber('+964 770 123 4567'), '9647701234567');
    expect(whatsappNumber('009647701234567'), '9647701234567');
    expect(whatsappNumber('7701234567'), '9647701234567');
    expect(whatsappNumber('123'), isNull);
  });

  testWidgets('the requests screen approves a pending request and shows the result', (tester) async {
    var status = 'pending';
    final posted = <String>[];
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async {
        Object? data;
        if (r.url.path.endsWith('/portal-settings')) {
          data = {'show_debt': false};
        } else if (r.method == 'POST') {
          posted.add('${r.url.path} ${r.body}');
          status = 'approved';
          data = {'id': 'r1', 'status': status};
        } else {
          data = [
            {
              'id': 'r1',
              'number': 'R-1001',
              'subscriber_id': 's1',
              'subscriber_name': 'علي حسن',
              'package_name': 'Fiber 50',
              'quoted_price': 35000,
              'status': status,
              'created_at': '2026-11-20T00:00:00Z',
            },
          ];
        }
        return http.Response.bytes(utf8.encode(jsonEncode({'success': true, 'data': data})), 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: SubscriberPortalRequestsScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('علي حسن'), findsOneWidget);
    expect(find.text('بانتظار ردّك'), findsOneWidget);
    await tester.tap(find.text('قبول'));
    await tester.pumpAndSettle();
    expect(posted.single, contains('"decision":"approve"'));
    expect(find.text('مقبول — بانتظار التفعيل'), findsOneWidget);
    expect(find.text('قبول'), findsNothing);
    expect(find.text('تعذّر التنفيذ'), findsOneWidget);
  });

  testWidgets('a switched-off service shows a clear message, not a crash', (tester) async {
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((_) async => http.Response('Cannot GET', 404)),
    );
    await tester.pumpWidget(MaterialApp(home: SubscriberPortalRequestsScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('خدمة مشترك نت غير مفعّلة بعد'), findsOneWidget);
  });

  test('an already-linked record is unlinked and re-invited only after the agent confirms', () async {
    final calls = <String>[];
    var linked = true;
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async {
        calls.add('${r.method} ${r.url.path}');
        if (r.method == 'DELETE') {
          linked = false;
          return http.Response(jsonEncode({'success': true, 'data': null}), 200);
        }
        if (linked) {
          return http.Response(
            jsonEncode({'success': false, 'error': 'record_already_linked'}),
            409,
          );
        }
        return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'id': 'i1',
              'code': 'ABCD2345',
              'masked_phone': '67',
              'expires_at': '2026-11-17T10:00:00Z',
            },
          }),
          200,
        );
      }),
    );
    final refused = await inviteWithRelink(client, 's1', confirmRelink: () async => false);
    expect(refused, isNull);
    expect(calls.where((c) => c.startsWith('DELETE')), isEmpty);
    final invitation = await inviteWithRelink(client, 's1', confirmRelink: () async => true);
    expect(invitation?.code, 'ABCD2345');
    expect(calls, contains('DELETE /api/v1/agent/subscriber-links/s1'));
  });

  test('cancelling the link asks first, and an unlinked subscriber gets a clear message', () async {
    final calls = <String>[];
    var linked = true;
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async {
        calls.add('${r.method} ${r.url.path}');
        if (!linked) {
          return http.Response(jsonEncode({'success': false, 'error': 'not_linked'}), 404);
        }
        linked = false;
        return http.Response(jsonEncode({'success': true, 'data': null}), 200);
      }),
    );
    expect(await unlinkFromPortal(client, 's1', confirm: () async => false), isFalse);
    expect(calls, isEmpty);
    expect(await unlinkFromPortal(client, 's1', confirm: () async => true), isTrue);
    expect(calls, ['DELETE /api/v1/agent/subscriber-links/s1']);
    await expectLater(
      unlinkFromPortal(client, 's1', confirm: () async => true),
      throwsA(isA<PortalException>().having((e) => e.message, 'message', 'المشترك غير مربوط بتطبيق مشترك نت')),
    );
  });

  testWidgets('the support tab lists tickets, opens one, and sends the agent reply', (tester) async {
    final posted = <String>[];
    var status = 'open';
    final messages = <Map<String, Object>>[
      {'from_subscriber': true, 'author': 'علي حسن', 'text': 'الإنترنت ينقطع مساءً', 'at': '2026-11-20T18:00:00Z'},
    ];
    Map<String, Object> ticket() => {
      'id': 't1',
      'number': 'T-101',
      'subscriber_id': 's1',
      'subscriber_name': 'علي حسن',
      'category': 'connection',
      'status': status,
      'created_at': '2026-11-20T18:00:00Z',
      'updated_at': '2026-11-20T18:00:00Z',
      'messages': messages,
    };
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async {
        Object? data;
        if (r.url.path.endsWith('/portal-settings')) {
          data = {'show_debt': false};
        } else if (r.url.path.endsWith('/renewal-requests')) {
          data = [];
        } else if (r.method == 'POST' && r.url.path.endsWith('/messages')) {
          posted.add(r.body);
          messages.add({'from_subscriber': false, 'author': 'مكتب', 'text': 'سنفحص الخط', 'at': '2026-11-20T19:00:00Z'});
          status = 'answered';
          data = ticket();
        } else if (r.url.path.endsWith('/support-tickets')) {
          data = [ticket()];
        }
        return http.Response.bytes(utf8.encode(jsonEncode({'success': true, 'data': data})), 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: SubscriberPortalRequestsScreen(client: client)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الدعم'));
    await tester.pumpAndSettle();
    expect(find.text('علي حسن'), findsOneWidget);
    expect(find.text('بانتظار ردّك'), findsOneWidget);
    await tester.tap(find.text('علي حسن'));
    await tester.pumpAndSettle();
    expect(find.text('الإنترنت ينقطع مساءً'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'سنفحص الخط');
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pumpAndSettle();
    expect(posted.single, '{"text":"سنفحص الخط"}');
    expect(find.text('سنفحص الخط'), findsOneWidget);
  });

  final netCheck = {
    'title': 'واتساب بطيء عندك',
    'advice': 'سرعة الإنترنت العامة جيدة. أرسل النتيجة للدعم ليتابعها وكيلك.',
    'rows': [
      {'label': 'الواي فاي', 'state': 'ok', 'detail': 'إشارة قوية'},
      {'label': 'واتساب', 'state': 'warning', 'detail': '0.9 ميغابت · 110 ms', 'bar': 0.04},
      {'label': 'تيك توك', 'state': 'failed', 'detail': 'لا يفتح', 'bar': null},
      {'label': 'سرعة الباقة', 'state': 'info', 'detail': '35 ميغابت'},
      'junk',
    ],
  };

  test('a ticket from the service check parses its result card; others have none', () {
    PortalTicket parse(Object? card) => PortalTicket.fromJson({
      'id': 't1',
      'number': 'T-101',
      'subscriber_name': 'علي',
      'category': 'connection',
      'status': 'open',
      'messages': [],
      'net_check': card,
    });
    final c = parse(netCheck).netCheck!;
    expect(c.title, 'واتساب بطيء عندك');
    expect(c.rows.map((r) => r.label), ['الواي فاي', 'واتساب', 'تيك توك', 'سرعة الباقة']);
    expect(c.rows[1].bar, 0.04);
    expect(c.rows[0].bar, isNull);
    expect(c.rows[2].state, 'failed');
    expect(parse(null).netCheck, isNull);
    expect(parse('x').netCheck, isNull);
    expect(parse({'rows': []}).netCheck, isNull);
  });

  testWidgets('the ticket screen shows the service check card above the messages', (tester) async {
    final ticket = PortalTicket.fromJson({
      'id': 't1',
      'number': 'T-101',
      'subscriber_name': 'علي حسن',
      'category': 'connection',
      'status': 'open',
      'messages': [
        {'from_subscriber': true, 'author': 'علي حسن', 'text': 'نتيجة فحص الخدمة', 'at': '2026-11-20T18:00:00Z'},
      ],
      'net_check': netCheck,
    });
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async => http.Response('{}', 500)),
    );
    await tester.pumpWidget(MaterialApp(home: PortalTicketScreen(client: client, ticket: ticket)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ticket-net-check')), findsOneWidget);
    expect(find.text('واتساب بطيء عندك'), findsOneWidget);
    expect(find.textContaining('سرعة الإنترنت العامة جيدة'), findsOneWidget);
    expect(find.text('0.9 ميغابت · 110 ms'), findsOneWidget);
    expect(find.text('لا يفتح'), findsOneWidget);
    expect(find.byKey(const Key('net-check-bar-واتساب')), findsOneWidget);
    expect(find.byKey(const Key('net-check-bar-الواي فاي')), findsNothing);
    expect(find.text('نتيجة فحص الخدمة'), findsOneWidget);
  });

  test('tickets parse with labels the agent understands', () {
    final t = PortalTicket.fromJson({
      'id': 't1',
      'number': 'T-101',
      'subscriber_id': 's1',
      'subscriber_name': 'علي',
      'category': 'billing',
      'status': 'answered',
      'created_at': '2026-11-20T18:00:00Z',
      'updated_at': '2026-11-20T19:00:00Z',
      'messages': [
        {'from_subscriber': true, 'author': 'علي', 'text': 'سؤال', 'at': '2026-11-20T18:00:00Z'},
      ],
    });
    expect(t.categoryLabel, 'المحاسبة');
    expect(t.statusLabel, 'تم الرد');
    expect(t.awaitingAgent, isFalse);
    expect(t.messages.single.fromSubscriber, isTrue);
  });

  testWidgets('opening from quick access lands on the support tab with readable tab labels', (tester) async {
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async {
        Object? data = [];
        if (r.url.path.endsWith('/portal-settings')) data = {'show_debt': false};
        if (r.url.path.endsWith('/support-tickets')) {
          data = [
            {
              'id': 't1', 'number': 'T-101', 'subscriber_id': 's1', 'subscriber_name': 'سارة',
              'category': 'help', 'status': 'open', 'created_at': '2026-11-20T18:00:00Z',
              'updated_at': '2026-11-20T18:00:00Z', 'messages': [],
            },
          ];
        }
        return http.Response.bytes(utf8.encode(jsonEncode({'success': true, 'data': data})), 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(
      home: SubscriberPortalRequestsScreen(client: client, initialTab: 1),
    ));
    await tester.pumpAndSettle();
    expect(find.text('سارة'), findsOneWidget);
    final tabBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBar.labelColor, Colors.white);
    expect(tabBar.unselectedLabelColor, isNotNull);
    expect(tabBar.indicatorColor, Colors.white);
  });

  testWidgets('the invite control in the subscriber card shows its icon with the word دعوة', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: PortalInviteButton(onPressed: null, busy: false)),
    ));
    expect(find.text('دعوة'), findsOneWidget);
    expect(find.byIcon(Icons.phone_iphone_rounded), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: PortalInviteButton(onPressed: null, busy: true)),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
  testWidgets('the agent allows package changes, sees a change request, and sends an announcement', (tester) async {
    var allowChange = false;
    final puts = <String>[];
    final announced = <String>[];
    final client = SubscriberPortalClient(
      gatewayUrl: 'https://gw.test',
      getIdToken: () async => 'token',
      client: MockClient((r) async {
        Object? data = [];
        if (r.url.path.endsWith('/portal-settings')) {
          if (r.method == 'PUT') {
            puts.add(r.body);
            allowChange = (jsonDecode(r.body) as Map)['allow_package_change'] == true;
          }
          data = {'show_debt': false, 'allow_package_change': allowChange};
        } else if (r.url.path.endsWith('/announcements')) {
          announced.add((jsonDecode(r.body) as Map)['text'] as String);
          data = {'recipients': 4};
        } else if (r.url.path.endsWith('/renewal-requests')) {
          data = [
            {
              'id': 'r2',
              'number': 'R-1002',
              'subscriber_id': 's1',
              'subscriber_name': 'علي حسن',
              'package_name': 'Fiber 100',
              'current_package_name': 'Fiber 50',
              'package_change': true,
              'quoted_price': 50000,
              'status': 'pending',
              'created_at': '2026-11-20T00:00:00Z',
            },
          ];
        }
        return http.Response.bytes(utf8.encode(jsonEncode({'success': true, 'data': data})), 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: SubscriberPortalRequestsScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('تغيير الباقة: Fiber 50 ← Fiber 100 — 50000 د.ع'), findsOneWidget);

    await tester.tap(find.text('السماح بطلب تغيير الباقة'));
    await tester.pumpAndSettle();
    expect(puts.single, '{"allow_package_change":true}');

    await tester.tap(find.byTooltip('إعلان للمشتركين'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'صيانة الليلة من 2 إلى 4');
    await tester.tap(find.text('إرسال'));
    await tester.pumpAndSettle();
    expect(announced.single, 'صيانة الليلة من 2 إلى 4');
    expect(find.text('أُرسل الإعلان إلى 4 مشتركين.'), findsOneWidget);
  });
}
