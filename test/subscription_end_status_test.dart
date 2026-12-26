import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/subscription_request_service.dart';

void main() {
  SubscriptionEnd read(Object? value, {bool exists = true}) =>
      SubscriptionRequestService.subscriptionEndOf(
        exists: exists,
        value: value,
      );

  test('a missing endDate means no active subscription', () {
    expect(read(null, exists: false).status, SubscriptionEndStatus.absent);
  });

  test('an endDate that cannot be read is not shown as no subscription', () {
    expect(read('غير معروف').status, SubscriptionEndStatus.unreadable);
    expect(read({'x': 1}).status, SubscriptionEndStatus.unreadable);
  });

  test('known endDate formats are read as dates', () {
    final when = DateTime(2027, 1, 15, 10, 30);
    final millis = when.millisecondsSinceEpoch;
    for (final value in [
      millis,
      '$millis',
      when.toIso8601String(),
      '2027-01-15 10:30:00',
    ]) {
      final end = read(value);
      expect(end.status, SubscriptionEndStatus.found, reason: '$value');
      expect(end.end, when, reason: '$value');
    }
  });
}
