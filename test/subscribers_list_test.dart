import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/subscribers_screen.dart';

Subscriber _subscriber(String name, int daysLeft, {double price = 0}) {
  final now = DateTime.now();
  return Subscriber(
    user: '$name@test',
    name: name,
    phone: '',
    address: '',
    ip: '100.74.18.165',
    type: 'Normal',
    price: price,
    startDate: now.subtract(const Duration(days: 30)),
    endDate: now.add(Duration(days: daysLeft, hours: 1)),
  );
}

void main() {
  late List<Subscriber> saved;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    saved = List.of(AppStore.subscribers);
    AppStore.subscribers
      ..clear()
      ..addAll([
        _subscriber('سالم', 20),
        _subscriber('كريم', 2),
        _subscriber('ماهر', -5),
      ]);
  });

  tearDown(
    () => AppStore.subscribers
      ..clear()
      ..addAll(saved),
  );

  Future<void> pumpList(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SubscribersScreen()));
    await tester.pump();
  }

  testWidgets('filter chips narrow the phone cards', (tester) async {
    await pumpList(tester);
    expect(find.text('سالم'), findsOneWidget);
    expect(find.text('ماهر'), findsOneWidget);

    await tester.ensureVisible(find.text('المنتهون '));
    await tester.pump();
    await tester.tap(find.text('المنتهون '));
    await tester.pump();

    expect(find.text('سالم'), findsNothing);
    expect(find.text('ماهر'), findsOneWidget);
  });

  testWidgets('cards label the action by subscription state', (tester) async {
    await pumpList(tester);
    expect(find.text('تجديد'), findsNWidgets(2));
    expect(find.text('تفعيل'), findsOneWidget);
    expect(find.text('بقي يومان'), findsOneWidget);
  });

  testWidgets('cards show connection state and a separate debt pill', (
    tester,
  ) async {
    AppStore.subscribers.first
      ..liveOnline = true
      ..carriedDebt = 25000;
    await pumpList(tester);
    expect(find.text('متصل'), findsOneWidget);
    expect(find.text('غير متصل'), findsNWidgets(2));
    expect(find.text('دين ${moneyText(25000)}'), findsOneWidget);
    expect(find.textContaining(' · عليه'), findsNothing);
  });

  testWidgets('the username is its own text and the buttons carry icons', (
    tester,
  ) async {
    await pumpList(tester);
    // اليوزر نص مستقل باتجاهه، لا مدموجاً مع الباقة في سطر واحد.
    expect(find.text('سالم@test'), findsOneWidget);
    expect(find.byIcon(Icons.bolt_rounded), findsNWidgets(2));
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
  });

  testWidgets('the IP is blue only for an online subscriber', (tester) async {
    AppStore.subscribers.first.liveOnline = true;
    await pumpList(tester);
    final ips = tester
        .widgetList<Text>(find.text('100.74.18.165'))
        .map((t) => t.style?.color)
        .toList();
    expect(ips.where((c) => c == const Color(0xFF1E88E5)).length, 1);
    expect(ips.length, 3);
  });

  testWidgets('no floating add button over the list', (tester) async {
    await pumpList(tester);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('the view toggle switches to the table', (tester) async {
    await pumpList(tester);
    await tester.tap(find.byTooltip('عرض الجدول'));
    await tester.pump();

    expect(find.text('عمليات سريعة'), findsOneWidget);
    expect(find.text('تجديد'), findsNothing);
  });
}
