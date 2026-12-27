import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/subscriber_details_screen.dart';

Subscriber _subscriber({required int daysLeft, double carriedDebt = 0}) {
  final now = DateTime.now();
  return Subscriber(
    user: 'ali.k@fiber',
    name: 'علي كريم',
    phone: '07700000000',
    address: '',
    ip: '100.74.18.165',
    type: 'Normal',
    price: 25000,
    startDate: now.subtract(const Duration(days: 30)),
    endDate: now.add(Duration(days: daysLeft, hours: 1)),
  )..carriedDebt = carriedDebt;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpDetails(WidgetTester tester, Subscriber s) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: SubscriberDetailsScreen(subscriber: s)),
    );
    await tester.pump();
  }

  testWidgets('details header shows days ring, status and connection', (
    tester,
  ) async {
    await pumpDetails(tester, _subscriber(daysLeft: 12)..liveOnline = true);

    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(const Key('details-days-ring')), findsOneWidget);
    expect(find.text('فعّال'), findsOneWidget);
    expect(find.text('متصل'), findsOneWidget);
    expect(find.text('12 يوماً'), findsOneWidget);

    final user = tester.widget<Text>(find.byKey(const Key('details-user')));
    expect(user.data, 'ali.k@fiber');
    expect(user.textDirection, TextDirection.ltr);
  });

  testWidgets('details header labels debt and offline subscribers', (
    tester,
  ) async {
    await pumpDetails(tester, _subscriber(daysLeft: -3, carriedDebt: 15000));

    expect(find.text('منتهٍ'), findsWidgets);
    expect(find.text('غير متصل'), findsOneWidget);
    expect(find.text('الدين'), findsOneWidget);
  });

  testWidgets('all five tabs stay reachable', (tester) async {
    await pumpDetails(tester, _subscriber(daysLeft: 12));
    for (final tab in ['عام', 'عمليات الديون', 'فواتير', 'مدفوعات', 'تعديل']) {
      expect(find.widgetWithText(Tab, tab), findsOneWidget);
    }
    await tester.ensureVisible(find.widgetWithText(Tab, 'تعديل'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'تعديل'));
    await tester.pumpAndSettle();
    expect(find.text('تعديل بيانات المشترك'), findsOneWidget);
  });

  testWidgets(
    'a later payment of the activation balance reads as debt payment',
    (tester) async {
      final s = _subscriber(daysLeft: 20);
      final activatedAt = DateTime.now().subtract(const Duration(days: 5));
      final paidAt = DateTime.now().subtract(const Duration(days: 1));
      AppStore.dailyTaskEvents
        ..clear()
        ..addAll([
          DailyTaskEvent(
            type: 'activation',
            subscriberUser: s.user,
            subscriberName: s.name,
            at: activatedAt,
            amount: 15000,
          ),
          DailyTaskEvent(
            type: 'debt_added',
            subscriberUser: s.user,
            subscriberName: s.name,
            at: activatedAt,
            amount: 10000,
          ),
          DailyTaskEvent(
            type: DailyTaskEvent.debtEntryCollectionType,
            subscriberUser: s.user,
            subscriberName: s.name,
            at: paidAt,
            amount: 10000,
            note: 'واصل من اشتراك الشهر الحالي',
          ),
        ]);
      addTearDown(AppStore.dailyTaskEvents.clear);
      await pumpDetails(tester, s);
      await tester.tap(find.widgetWithText(Tab, 'عمليات الديون'));
      await tester.pumpAndSettle();

      expect(find.text('تسديد دين'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('واصل عند التفعيل'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
      expect(find.text('واصل عند التفعيل'), findsOneWidget);
    },
  );
}
