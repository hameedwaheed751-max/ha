import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/packages_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppStore.packages.clear();
    AppStore.subscribers.clear();
  });

  test(
    'remote package payloads do not overwrite a freshly changed local package list',
    () {
      AppStore.packages.clear();
      AppStore.addPackage(PackagePlan(name: 'برو', price: 10000));

      AppStore.applyPackagesPayload(<String, dynamic>{
        'pkg_0': {'name': 'قديم', 'price': 5000},
      }, fromRemote: true);

      expect(AppStore.packages.map((e) => e.name), ['برو']);
    },
  );

  test('a remote snapshot with a newer subscriber revision but an older '
      'packages revision keeps the local prices', () {
    AppStore.packages.clear();
    AppStore.packagesRevision = 2000;
    AppStore.mergeSasPackages(['Fiber 50']);
    AppStore.packages.single.price = 25000;

    final snapshot = {
      'settings': {'subscribersRevision': 3000, 'packagesRevision': 1000},
      'packagesList': [
        {'name': 'Fiber 50', 'price': 0, 'sas': true},
      ],
    };
    AppStore.applyPackagesPayload(
      snapshot['packagesList'],
      fromRemote: true,
      remoteRevision: AppStore.remotePackagesRevision(snapshot, 3000),
    );
    expect(AppStore.packages.single.price, 25000);

    // نسخة أحدث فعلاً تُطبَّق، ثم لا تعود نسخة أقدم منها.
    AppStore.applyPackagesPayload(
      [
        {'name': 'Fiber 50', 'price': 30000, 'sas': true},
      ],
      fromRemote: true,
      remoteRevision: 4000,
    );
    expect(AppStore.packages.single.price, 30000);
    expect(AppStore.packagesRevision, 4000);
    AppStore.packagesRevision = 0;
  });

  test('an explicit zero price or cost survives save and reload', () {
    final plan = PackagePlan(name: 'مجانية', price: 0, cost: 0)
      ..hasPrice = true
      ..hasCost = true;
    final back = PackagePlan.fromJson(plan.toJson());
    expect(back.hasPrice, isTrue);
    expect(back.hasCost, isTrue);
    expect(back.price, 0);
    expect(back.cost, 0);

    final unset = PackagePlan.fromJson(
      PackagePlan(name: 'x', price: 0).toJson(),
    );
    expect(unset.hasPrice, isFalse);
    expect(unset.hasCost, isFalse);
    final old = PackagePlan.fromJson({
      'name': 'y',
      'price': 30000,
      'cost': 22000,
    });
    expect(old.hasPrice, isTrue);
    expect(old.hasCost, isTrue);
  });

  testWidgets('typing 0 keeps the zero and clears the warning', (tester) async {
    AppStore.mergeSasPackages(['Free']);
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('cost-Free')), '0');
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('price-Free')), '0');
    await tester.pump();
    final plan = AppStore.packages.single;
    expect(plan.hasCost, isTrue);
    expect(plan.hasPrice, isTrue);
    expect(find.textContaining('أدخل'), findsNothing);
    expect(find.textContaining('من الساس — الربح'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    AppStore.packages.clear();
    AppStore.applyPackagesPayload(jsonDecode(prefs.getString('packages')!));
    expect(AppStore.packages.single.hasCost, isTrue);
    expect(AppStore.packages.single.hasPrice, isTrue);

    // مسح الخانة يرجعها «بلا سعر».
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('0'), findsNWidgets(2));
    await tester.enterText(find.byKey(const ValueKey('price-Free')), '');
    await tester.pump();
    expect(AppStore.packages.single.hasPrice, isFalse);
  });

  test('FiberX packages keep their flag and lose it when gone', () {
    AppStore.mergeFiberxPackages([(name: 'لايت', price: 22000)]);
    final back = PackagePlan.fromJson(AppStore.packages.single.toJson());
    expect(back.fromFiberx, isTrue);
    expect(back.cost, 22000);

    AppStore.mergeFiberxPackages([(name: 'برو', price: 28000)]);
    expect(
      AppStore.packages.firstWhere((p) => p.name == 'لايت').fromFiberx,
      isFalse,
    );
    // قائمة فارغة تعني فشل القراءة فلا يتغير شيء.
    expect(AppStore.mergeFiberxPackages(const []), 0);
    expect(
      AppStore.packages.firstWhere((p) => p.name == 'برو').fromFiberx,
      isTrue,
    );
  });

  testWidgets('FiberX packages get their own section and cannot be deleted', (
    tester,
  ) async {
    AppStore.mergeSasPackages(['Fiber 50']);
    AppStore.mergeFiberxPackages([(name: 'لايت', price: 22000)]);
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();

    expect(find.text('باقات فايبر اكس (1)'), findsOneWidget);
    expect(find.textContaining('من فايبر اكس'), findsOneWidget);
    expect(find.text('22,000'), findsOneWidget);
    expect(find.byTooltip('حذف'), findsNothing);
  });

  testWidgets('no manual add; Arabic digits price saves automatically', (
    tester,
  ) async {
    AppStore.mergeSasPackages(['Fiber 50']);
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();

    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byIcon(Icons.add), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('price-Fiber 50')),
      '٢٥٠٠٠',
    );
    // يختفي سطر «باقة بدون سعر» فترتفع الخانات.
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('cost-Fiber 50')),
      '١٨٠٠٠',
    );
    await tester.pump();
    expect(find.text('25,000'), findsOneWidget);
    expect(find.text('18,000'), findsOneWidget);
    expect(AppStore.packages.single.price, 25000);
    expect(AppStore.packages.single.cost, 18000);
    expect(find.textContaining('من الساس — الربح'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('حفظ الأسعار'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('packages'), contains('25000'));
    expect(prefs.getString('packages'), contains('18000'));
  });

  testWidgets('an old non-SAS package can still be deleted', (tester) async {
    AppStore.addPackage(PackagePlan(name: 'قديمة', price: 5000));
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();

    expect(find.text('غير موجودة في الساس — أدخل كلفة الشراء'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.delete_rounded));
    await tester.pumpAndSettle();
    expect(AppStore.packages, isEmpty);
  });

  testWidgets('SAS packages show unpriced and cannot be deleted', (
    tester,
  ) async {
    AppStore.mergeSasPackages(['Fiber 50']);
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Fiber 50'), findsOneWidget);
    expect(
      find.text('من الساس — أدخل سعر البيع — أدخل كلفة الشراء'),
      findsOneWidget,
    );
    expect(find.text('1 باقة بدون سعر'), findsOneWidget);
    expect(find.byIcon(Icons.delete_rounded), findsNothing);
  });
}
