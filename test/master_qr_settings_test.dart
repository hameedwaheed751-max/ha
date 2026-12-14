import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/settings_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppStore.masterQr = '';
  });

  tearDown(() => AppStore.masterQr = '');

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
  }

  testWidgets('بلا باركود: زر «إرفاق باركود الماستر» ولا معاينة', (tester) async {
    await pumpSettings(tester);
    expect(find.byKey(const Key('master-qr-attach')), findsOneWidget);
    expect(find.byType(QrImageView), findsNothing);
  });

  testWidgets('مع باركود: معاينة + حذف يعيد زر الإرفاق', (tester) async {
    AppStore.masterQr = '00020101021226QIPAY-7012';
    await pumpSettings(tester);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.byKey(const Key('master-qr-attach')), findsNothing);

    await tester.tap(find.byKey(const Key('master-qr-remove')));
    await tester.pump();
    expect(AppStore.masterQr, '');
    expect(find.byType(QrImageView), findsNothing);
    expect(find.byKey(const Key('master-qr-attach')), findsOneWidget);
  });
}
