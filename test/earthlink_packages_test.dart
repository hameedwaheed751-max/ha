import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/earthlink_mobile_service.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/packages_screen.dart';

// قيم وهمية فقط.
http.Response _json(Object body) =>
    http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.packages.clear();
  });

  test('باقات إيرثلنك تحمل علامتها وتفقدها عند اختفائها', () {
    AppStore.mergeEarthlinkPackages([(name: 'Turbo', price: 20000)]);
    final back = PackagePlan.fromJson(AppStore.packages.single.toJson());
    expect(back.fromEarthlink, isTrue);
    expect(back.fromFiberx, isFalse);
    expect(back.cost, 20000);

    AppStore.mergeEarthlinkPackages([(name: 'Plus', price: 30000)]);
    expect(AppStore.packages.firstWhere((p) => p.name == 'Turbo').fromEarthlink, isFalse);
    expect(AppStore.mergeEarthlinkPackages(const []), 0);
    expect(AppStore.packages.firstWhere((p) => p.name == 'Plus').fromEarthlink, isTrue);
  });

  test('جلب الباقات يطلب كلفة الباقة التي لا كلفة لها فقط', () async {
    AppStore.packages.add(PackagePlan(name: 'Plus', price: 35000, cost: 28000));
    final costAsked = <String>[];
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/token')) {
        return _json({'access_token': 'FAKE.a.b', 'expires_in': 3599});
      }
      if (req.url.path.endsWith('/accounts/all')) {
        return _json({
          'value': [
            {'accountIndex': 110, 'accountName': 'Turbo'},
            {'accountIndex': 138, 'accountName': 'Plus'},
          ],
          'isSuccessful': true,
        });
      }
      if (req.url.path.endsWith('/affiliate/deposit/accountCost')) {
        costAsked.add(req.bodyFields['AccountID']!);
        return _json({
          'value': {'value': 20000, 'currencySign': 'IQD'},
          'isSuccessful': true,
        });
      }
      return http.Response('not found', 404);
    });
    final service = EarthlinkMobileService(username: 'agent@x', password: 'secret', client: client);
    final added = await service.syncPackages(save: false);
    expect(added, 1);
    expect(costAsked, ['110']);
    final turbo = AppStore.packages.firstWhere((p) => p.name == 'Turbo');
    expect(turbo.cost, 20000);
    expect(turbo.hasPrice, isFalse);
    final plus = AppStore.packages.firstWhere((p) => p.name == 'Plus');
    expect(plus.cost, 28000);
    expect(plus.price, 35000);
    expect(plus.fromEarthlink, isTrue);
    service.dispose();
  });

  testWidgets('باقات إيرثلنك في قسم خاص ولا تُحذف', (tester) async {
    AppStore.mergeEarthlinkPackages([(name: 'Turbo', price: 20000)]);
    await tester.pumpWidget(const MaterialApp(home: PackagesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('باقات إيرثلنك (1)'), findsOneWidget);
    expect(find.textContaining('من إيرثلنك'), findsOneWidget);
    expect(find.text('20,000'), findsOneWidget);
    expect(find.byTooltip('حذف'), findsNothing);
  });
}
