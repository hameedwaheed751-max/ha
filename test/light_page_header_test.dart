import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/accounting_reports_screen.dart';
import 'package:untitled/screens/add_subscriber_screen.dart';
import 'package:untitled/screens/today_tasks_screen.dart';
import 'package:untitled/theme/app_design.dart';

/// الشريط القديم كان يفك صورة PNG بحجم 900 كيلوبايت في كل شاشة، وهذا ثقيل
/// على الأجهزة الضعيفة. الشريط الجديد تدرّج لوني فقط.
bool _usesGlossyImage(WidgetTester tester) => tester
    .widgetList<Image>(find.byType(Image))
    .any(
      (image) =>
          image.image is AssetImage &&
          (image.image as AssetImage).assetName.contains('Glossy'),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.accountingActivations.clear();
    AppStore.dailyTaskEvents.clear();
  });

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1170, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: home));
    await tester.pump();
  }

  for (final (name, screen, title) in [
    ('add subscriber', const AddSubscriberScreen(), 'إضافة مشترك'),
    ('today tasks', const TodayTasksScreen(), 'المهام اليومية'),
    (
      'accounting reports',
      const AccountingReportsScreen(),
      'التقارير الحسابية',
    ),
  ]) {
    testWidgets('$name uses the light gradient header', (tester) async {
      await pump(tester, screen);
      expect(_usesGlossyImage(tester), isFalse);
      expect(find.byType(AppGradientAppBar), findsOneWidget);
      expect(find.text(title), findsOneWidget);
    });
  }
}
