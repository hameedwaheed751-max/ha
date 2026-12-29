import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/sas_api_service.dart';
import 'package:untitled/screens/managers_screen.dart';

Subscriber _sub(String user, String parent, {int daysLeft = 20}) => Subscriber(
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
  source: 'sas',
  sasData: {'parent_username': parent},
);

void main() {
  testWidgets('يعرض الوكلاء وعند الضغط تظهر مشتركو الوكيل فقط', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ManagersScreen(
          loadManagers: () async => const [
            SasSubManager(
              id: 8479,
              username: 'admin@hameed',
              name: 'حميد وحيد',
              balance: 25000,
              usersCount: 2,
            ),
          ],
          loadOwnBalance: () async => 504000,
          subscribers: () => [
            _sub('1@hameed', 'admin@hameed'),
            _sub('2@hameed', 'admin@hameed', daysLeft: -2),
            _sub('3', 'admin@tebara2'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('مشتركو حسابي'), findsOneWidget);
    expect(find.text('حميد وحيد'), findsOneWidget);
    expect(find.textContaining('الرصيد 25,000'), findsOneWidget);
    expect(find.textContaining('الرصيد 504,000'), findsOneWidget);

    await tester.tap(find.text('حميد وحيد'));
    await tester.pumpAndSettle();

    expect(find.text('مشترك 1@hameed'), findsOneWidget);
    expect(find.text('مشترك 2@hameed'), findsOneWidget);
    expect(find.text('مشترك 3'), findsNothing);
    expect(find.text('منتهي'), findsOneWidget);
    expect(find.byKey(const ValueKey('row-number-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-number-2')), findsOneWidget);
  });

  testWidgets('بلا وكلاء تحت الحساب تظهر رسالة واضحة', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ManagersScreen(
          loadManagers: () async => const [],
          subscribers: () => [_sub('3', 'admin@me')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('لا يوجد وكلاء تحت حسابك في الساس.'), findsOneWidget);
  });

  testWidgets('فشل الساس يعرض إعادة المحاولة', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ManagersScreen(
          loadManagers: () async {
            calls++;
            throw Exception('offline');
          },
          subscribers: () => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });
}
