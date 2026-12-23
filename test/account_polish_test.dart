import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart' show errorText;
import 'package:untitled/services/agent_login_delete_client.dart';
import 'package:untitled/services/login_help.dart';
import 'package:untitled/widgets/deleted_agent_login_button.dart';

void main() {
  group('تذكرني لا يحفظ كلمة المرور', () {
    test('يحفظ البريد والاختيار فقط', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await saveLoginPreferences(prefs, email: 'ali@gmail.com', remember: true);
      expect(prefs.getBool(LoginPrefs.rememberMe), isTrue);
      expect(prefs.getString(LoginPrefs.savedEmail), 'ali@gmail.com');
      expect(prefs.getString(LoginPrefs.lastSignedInEmail), 'ali@gmail.com');
      expect(prefs.getKeys(), isNot(contains(LoginPrefs.legacyPassword)));
    });

    test('إلغاء تذكرني يمحو البريد المحفوظ ويبقي آخر بريد', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await saveLoginPreferences(prefs, email: 'ali@gmail.com', remember: false);
      expect(prefs.getBool(LoginPrefs.rememberMe), isFalse);
      expect(prefs.getString(LoginPrefs.savedEmail), isNull);
      expect(prefs.getString(LoginPrefs.lastSignedInEmail), 'ali@gmail.com');
    });

    test('كلمة مرور محفوظة من نسخة قديمة تُمحى عند الفتح', () async {
      SharedPreferences.setMockInitialValues({
        LoginPrefs.legacyPassword: 'secret123',
        LoginPrefs.rememberMe: true,
      });
      final prefs = await SharedPreferences.getInstance();
      await forgetSavedPassword(prefs);
      expect(prefs.getString(LoginPrefs.legacyPassword), isNull);
      expect(prefs.getBool(LoginPrefs.rememberMe), isTrue);
    });
  });

  group('errorText لأخطاء الحساب', () {
    test('لا يقول «تعذر الاتصال» لكلمة مرور خاطئة', () {
      final text = errorText(FirebaseAuthException(code: 'wrong-password'));
      expect(text, 'البريد الإلكتروني أو كلمة المرور غير صحيحة');
    });
    test('إعادة دخول مطلوبة لأسباب أمنية', () {
      expect(
        errorText(FirebaseAuthException(code: 'requires-recent-login')),
        contains('سجّل الخروج'),
      );
    });
    test('لا إنترنت يبقى رسالة اتصال', () {
      expect(
        errorText(FirebaseAuthException(code: 'network-request-failed')),
        contains('لا يوجد اتصال'),
      );
    });
  });

  group('validateRegistration', () {
    String? check({
      String name = 'علي حسن',
      String phone = '07701234567',
      String email = 'ali@gmail.com',
      String password = 'secret1',
      String? confirm,
    }) => validateRegistration(
      name: name,
      phone: phone,
      email: email,
      password: password,
      confirm: confirm ?? password,
    );

    test('البيانات الصحيحة مقبولة', () {
      expect(check(), isNull);
      expect(check(phone: '+964 770 123 4567'), isNull);
      expect(check(phone: '٠٧٧٠١٢٣٤٥٦٧'), isNull);
    });
    test('حقل فارغ', () {
      expect(check(name: ' '), 'يرجى ملء جميع الحقول قبل إرسال الطلب');
    });
    test('رقم موبايل غير عراقي أو ناقص', () {
      expect(check(phone: '0770123'), contains('رقم موبايل صحيح'));
      expect(check(phone: '05012345678'), contains('رقم موبايل صحيح'));
    });
    test('بريد بلا @', () {
      expect(check(email: 'ali_sas'), contains('وليس اسم مستخدم الساس'));
    });
    test('كلمة مرور قصيرة', () {
      expect(check(password: '12345'), contains('6 أحرف'));
    });
    test('كلمتا مرور مختلفتان', () {
      expect(check(confirm: 'other12'), 'كلمتا المرور غير متطابقتين');
    });
  });

  group('DeletedAgentLoginButton', () {
    Future<void> pump(
      WidgetTester tester,
      Future<AgentLoginDeleteOutcome> Function(String uid) delete,
    ) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeletedAgentLoginButton(uid: 'agent1', deleteLogin: delete),
        ),
      ),
    );

    testWidgets('يعيد حذف حساب الدخول ويعرض النجاح', (tester) async {
      final calls = <String>[];
      await pump(tester, (uid) async {
        calls.add(uid);
        return AgentLoginDeleteOutcome.deleted;
      });
      await tester.tap(find.text('حذف حساب الدخول'));
      await tester.pumpAndSettle();
      expect(calls, ['agent1']);
      expect(find.textContaining('حُذف حساب الدخول'), findsOneWidget);
    });

    testWidgets('الفشل يقول ذلك', (tester) async {
      await pump(tester, (_) async => AgentLoginDeleteOutcome.failed);
      await tester.tap(find.text('حذف حساب الدخول'));
      await tester.pumpAndSettle();
      expect(find.textContaining('تعذر حذف حساب الدخول'), findsOneWidget);
    });
  });
}
