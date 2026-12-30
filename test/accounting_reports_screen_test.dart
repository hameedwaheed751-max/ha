import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/accounting_reports_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.accountingActivations.clear();
    AppStore.dailyTaskEvents.clear();
  });

  tearDown(() {
    AppStore.accountingActivations.clear();
    AppStore.dailyTaskEvents.clear();
  });

  testWidgets('report fits a phone and shows the payment status', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    final at = DateTime(now.year, now.month, 1, 10);
    AppStore.accountingActivations.add(
      AccountingActivationRecord(
        subscriberUser: 'ali.fiber',
        subscriberName: 'علي حسن عبد الأمير',
        packageName: 'Fiber 35',
        saleAmount: 35000,
        sasDeduction: 29000,
        at: at,
      ),
    );
    AppStore.dailyTaskEvents.addAll(
      DailyTaskEvent.activationSettlement(
        subscriberUser: 'ali.fiber',
        subscriberName: 'علي حسن عبد الأمير',
        at: at,
        collected: 10000,
        remaining: 25000,
        note: 'تفعيل',
      ),
    );

    await tester.pumpWidget(const MaterialApp(home: AccountingReportsScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('المبيعات حسب الباقة'), findsOneWidget);
    expect(find.text('Fiber 35'), findsWidgets);
    expect(find.byKey(const ValueKey('package-row-sas|Fiber 35')), findsOneWidget);
    expect(find.text('الربح'), findsWidgets);
    // دين 25,000 أكبر من ربح 6,000: الربح كله في ذمة المشترك.
    expect(find.text('مقبوض فعلاً'), findsOneWidget);
    expect(find.text('في ذمة المشتركين'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('profit-unpaid')),
        matching: find.text('6,000 د.ع'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('profit-collected')),
        matching: find.text('0 د.ع'),
      ),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('واصل عند التفعيل'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('واصل عند التفعيل'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('تسديد جزء'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('تسديد جزء'), findsOneWidget);
    expect(find.text('واصل 10,000 د.ع · دين 25,000 د.ع'), findsOneWidget);
    // المبالغ القديمة المحيرة لم تعد ظاهرة.
    expect(find.text('فرق الفواتير عن صافي الدفعات'), findsNothing);
    expect(find.text('الدفعات الموجبة المسجلة'), findsNothing);

    final exception = tester.takeException();
    expect(
      exception,
      isNull,
      reason: exception is FlutterError
          ? exception.toStringDeep()
          : '$exception',
    );
  });

  testWidgets('activations are shown ten per page', (tester) async {
    tester.view.physicalSize = const Size(390, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    for (var i = 1; i <= 12; i++) {
      AppStore.accountingActivations.add(
        AccountingActivationRecord(
          subscriberUser: 'user$i',
          subscriberName: 'مشترك $i',
          packageName: 'Fiber 35',
          saleAmount: 35000,
          sasDeduction: 29000,
          at: DateTime(now.year, now.month, 1, 8, i),
        ),
      );
    }

    await tester.pumpWidget(const MaterialApp(home: AccountingReportsScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    // الأحدث أولاً: الصفحة الأولى من 12 إلى 3.
    expect(find.text('مشترك 12', skipOffstage: false), findsOneWidget);
    expect(find.text('مشترك 3', skipOffstage: false), findsOneWidget);
    expect(find.text('مشترك 2', skipOffstage: false), findsNothing);

    expect(find.byKey(const ValueKey('page-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('page-3')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('page-2')));
    await tester.pump();

    expect(find.text('مشترك 2', skipOffstage: false), findsOneWidget);
    expect(find.text('مشترك 1', skipOffstage: false), findsOneWidget);
    expect(find.text('مشترك 12', skipOffstage: false), findsNothing);
  });

  testWidgets('dark mode renders and FTTH sales get their own row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now();
    for (final (user, source) in [('sas.user', 'sas'), ('ftth.user', 'ftth')]) {
      AppStore.accountingActivations.add(
        AccountingActivationRecord(
          subscriberUser: user,
          subscriberName: 'name $user',
          packageName: 'p',
          saleAmount: 35000,
          sasDeduction: 29000,
          at: DateTime(now.year, now.month, 1, 9),
          source: source,
        ),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const AccountingReportsScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('المبيعات حسب الباقة'), findsOneWidget);
    expect(find.text('name sas.user'), findsOneWidget);
    expect(find.text('name ftth.user'), findsOneWidget);
    expect(find.byKey(const ValueKey('package-row-sas|p')), findsOneWidget);
    expect(find.byKey(const ValueKey('package-row-ftth|p')), findsOneWidget);
    // سطر المجموع: تفعيلان، بيع 70,000 وربح 12,000.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('package-total')),
        matching: find.text('70,000 د.ع'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('package-total')),
        matching: find.text('12,000 د.ع'),
      ),
      findsOneWidget,
    );
    final exception = tester.takeException();
    expect(exception, isNull, reason: '$exception');
  });
}
