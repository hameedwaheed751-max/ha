import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/services/extension_notice.dart';

Subscriber _sub(DateTime end) => Subscriber(
  user: 'ext-user',
  name: 'علي',
  phone: '07700000000',
  address: '',
  ip: '',
  type: 'Normal',
  price: 30000,
  startDate: end.subtract(const Duration(days: 30)),
  endDate: end,
);

void main() {
  final before = DateTime(2026, 12, 29, 22);

  test('تمديد ناجح يغطّي «قرب الانتهاء» ثم يرسل رسالة التمديد', () async {
    final calls = <String>[];
    String? sentMessage;
    String? sentEvent;
    final s = _sub(before.add(const Duration(days: 1)));

    final sent = await ExtensionNotice.afterExtension(
      s,
      previousEnd: before,
      template: 'مرحباً {name}، تم تمديد اشتراكك حتى {endDate}.',
      cover: (_) async => calls.add('cover'),
      send:
          (
            sub, {
            required message,
            required eventType,
            required eventId,
          }) async {
            calls.add('send');
            sentMessage = message;
            sentEvent = eventType;
            expect(eventId, contains(s.subscriberId));
          },
    );

    expect(sent, isTrue);
    expect(calls, ['cover', 'send']);
    expect(sentMessage, contains('تم تمديد'));
    expect(sentEvent, 'general_message');
  });

  test('إن لم يتغيّر تاريخ الانتهاء لا تُرسل رسالة ولا يُغطّى شيء', () async {
    final calls = <String>[];
    final sent = await ExtensionNotice.afterExtension(
      _sub(before),
      previousEnd: before,
      template: 'x',
      cover: (_) async => calls.add('cover'),
      send:
          (
            sub, {
            required message,
            required eventType,
            required eventId,
          }) async => calls.add('send'),
    );
    expect(sent, isFalse);
    expect(calls, isEmpty);
  });

  test('بلا رقم هاتف يُغطّى التنبيه ولا تُرسل رسالة', () async {
    final calls = <String>[];
    final s = _sub(before.add(const Duration(days: 1)))..phone = '';
    await ExtensionNotice.afterExtension(
      s,
      previousEnd: before,
      template: 'x',
      cover: (_) async => calls.add('cover'),
      send:
          (
            sub, {
            required message,
            required eventType,
            required eventId,
          }) async => calls.add('send'),
    );
    expect(calls, ['cover']);
  });
}
