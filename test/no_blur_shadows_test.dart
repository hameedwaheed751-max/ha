import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/dashboard_widgets.dart';
import 'package:untitled/screens/subscriber_details_screen.dart';
import 'package:untitled/screens/subscribers_screen.dart';
import 'package:untitled/theme/app_design.dart';
import 'package:untitled/theme/app_theme.dart';

/// الظلال المموّهة ثقيلة على الأجهزة الضعيفة (مثل سامسونج A2): كل بطاقة
/// تُعاد رسمها مع التمرير. الشكل الجديد يستعمل حدوداً رفيعة بدلها.
List<BoxShadow> _shadowsIn(WidgetTester tester) {
  final shadows = <BoxShadow>[];
  void add(Decoration? d) {
    if (d is BoxDecoration && d.boxShadow != null) {
      shadows.addAll(d.boxShadow!);
    }
  }

  for (final w in tester.widgetList<DecoratedBox>(find.byType(DecoratedBox))) {
    add(w.decoration);
  }
  for (final w in tester.widgetList<Ink>(find.byType(Ink))) {
    add(w.decoration);
  }
  return shadows;
}

Subscriber _subscriber(String name, int daysLeft) {
  final now = DateTime.now();
  return Subscriber(
    user: '$name@test',
    name: name,
    phone: '',
    address: '',
    ip: '100.74.18.165',
    type: 'Normal',
    price: 25000,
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
      ..addAll([_subscriber('سالم', 20), _subscriber('ماهر', -5)]);
  });

  tearDown(
    () => AppStore.subscribers
      ..clear()
      ..addAll(saved),
  );

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: home));
    await tester.pump();
  }

  testWidgets('subscriber cards have no blurred shadow in light mode', (
    tester,
  ) async {
    await pump(tester, const SubscribersScreen());
    expect(_shadowsIn(tester), isEmpty);
  });

  testWidgets('subscriber details has no blurred shadow in light mode', (
    tester,
  ) async {
    await pump(
      tester,
      SubscriberDetailsScreen(subscriber: AppStore.subscribers.first),
    );
    expect(_shadowsIn(tester), isEmpty);
  });

  testWidgets('shared cards and icon chips have no blurred shadow', (
    tester,
  ) async {
    await pump(
      tester,
      const Scaffold(
        body: Column(
          children: [
            AppCard(child: Text('بطاقة')),
            AppIconChip(icon: Icons.bolt_rounded, color: AppColors.blue),
          ],
        ),
      ),
    );
    expect(_shadowsIn(tester), isEmpty);
  });

  testWidgets('the floating bottom bar has no blurred shadow', (tester) async {
    await pump(
      tester,
      Scaffold(bottomNavigationBar: DashboardBottomBar(onSelected: (_) {})),
    );
    expect(_shadowsIn(tester), isEmpty);
  });
}
