import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/sas_api_service.dart';
import 'package:untitled/screens/managers_screen.dart';
import 'package:untitled/services/managers_overview.dart';

Subscriber _sub(
  String user,
  String parent, {
  int daysLeft = 20,
  String source = 'sas',
}) => Subscriber(
  user: user,
  name: 'مشترك $user',
  phone: '',
  address: '',
  ip: '',
  type: 'Normal',
  price: 30000,
  startDate: DateTime.now().subtract(const Duration(days: 5)),
  endDate: DateTime.now().add(Duration(days: daysLeft)),
  active: true,
  source: source,
  sasData: {'parent_username': parent},
);

const _accounts = [
  SasAccountRef(kind: SasKind.radius, id: '', title: 'الساس الأساسي'),
  SasAccountRef(kind: SasKind.ftth, id: '', title: 'FTTH'),
];

void main() {
  testWidgets('قسم لكل ساس مربوط برصيده، ووكلاؤه تحته بمشتركيهم', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ManagersScreen(
          loadData: () async => const ManagersData(
            accounts: _accounts,
            managers: {
              '': [
                SasSubManager(
                  id: 8479,
                  username: 'admin@hameed',
                  name: 'حميد وحيد',
                  balance: 25000,
                ),
              ],
            },
            balances: {'radius:': 504000, 'ftth:': 750000},
          ),
          subscribers: () => [
            _sub('1@hameed', 'admin@hameed'),
            _sub('2@hameed', 'admin@hameed', daysLeft: -2),
            _sub('3', 'admin@tebara2'),
            _sub('f1', '', source: 'ftth'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('الساس الأساسي'), findsOneWidget);
    expect(find.text('FTTH'), findsOneWidget);
    expect(find.text('مشتركو حسابي'), findsOneWidget);
    expect(find.text('حميد وحيد'), findsOneWidget);
    expect(find.textContaining('الرصيد 504,000'), findsWidgets);
    expect(find.textContaining('الرصيد 750,000'), findsOneWidget);
    expect(find.textContaining('الرصيد 25,000'), findsOneWidget);

    await tester.tap(find.text('حميد وحيد'));
    await tester.pumpAndSettle();
    expect(find.text('مشترك 1@hameed'), findsOneWidget);
    expect(find.text('مشترك 2@hameed'), findsOneWidget);
    expect(find.text('مشترك 3'), findsNothing);
    expect(find.text('منتهي'), findsOneWidget);
    expect(find.byKey(const ValueKey('row-number-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-number-2')), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('FTTH'));
    await tester.pumpAndSettle();
    expect(find.text('مشترك f1'), findsOneWidget);
    expect(find.text('مشترك 3'), findsNothing);
  });

  testWidgets('بلا ساسات مربوطة تظهر رسالة واضحة', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ManagersScreen(
          loadData: () async => const ManagersData(accounts: []),
          subscribers: () => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('لا توجد ساسات مربوطة بعد.'), findsOneWidget);
  });

  testWidgets('فشل القراءة يعرض إعادة المحاولة', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ManagersScreen(
          loadData: () async {
            calls++;
            throw Exception('offline');
          },
          subscribers: () => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });
}
