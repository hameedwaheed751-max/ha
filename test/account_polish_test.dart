import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/models.dart' show errorText;
import 'package:untitled/services/agent_login_delete_client.dart';
import 'package:untitled/services/login_help.dart';
import 'package:untitled/widgets/deleted_agent_login_button.dart';

class _MemorySecrets implements LoginSecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String password) async => value = password;
  @override
  Future<void> delete() async => value = null;
}

void main() {
  group('تذكرني يحفظ كلمة المرور مشفّرة', () {
    test('يحفظ البريد في الإعدادات وكلمة المرور في التخزين الآمن', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets();
      await saveLoginPreferences(
        prefs,
        email: 'ali@gmail.com',
        password: 'secret123',
        remember: true,
        secrets: secrets,
      );
      expect(prefs.getBool(LoginPrefs.rememberMe), isTrue);
      expect(prefs.getString(LoginPrefs.savedEmail), 'ali@gmail.com');
      expect(prefs.getString(LoginPrefs.lastSignedInEmail), 'ali@gmail.com');
      expect(secrets.value, 'secret123');
      // لا نسخة مكشوفة في الإعدادات.
      expect(prefs.getKeys(), isNot(contains(LoginPrefs.legacyPassword)));
      expect(
        await loadSavedPassword(prefs, secrets: secrets),
        'secret123',
      );
    });

    test('إلغاء تذكرني يمحو كلمة المرور والبريد المحفوظ', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets()..value = 'old';
      await saveLoginPreferences(
        prefs,
        email: 'ali@gmail.com',
        password: 'secret123',
        remember: false,
        secrets: secrets,
      );
      expect(prefs.getBool(LoginPrefs.rememberMe), isFalse);
      expect(prefs.getString(LoginPrefs.savedEmail), isNull);
      expect(prefs.getString(LoginPrefs.lastSignedInEmail), 'ali@gmail.com');
      expect(secrets.value, isNull);
      expect(await loadSavedPassword(prefs, secrets: secrets), isNull);
    });

    test('كلمة مرور مكشوفة من نسخة قديمة تنتقل للتخزين الآمن', () async {
      SharedPreferences.setMockInitialValues({
        LoginPrefs.legacyPassword: 'secret123',
        LoginPrefs.rememberMe: true,
      });
      final prefs = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets();
      expect(
        await loadSavedPassword(prefs, secrets: secrets),
        'secret123',
      );
      expect(prefs.getString(LoginPrefs.legacyPassword), isNull);
      expect(secrets.value, 'secret123');
    });

    test('بلا تذكرني لا تُرجع كلمة مرور وتُمحى القديمة', () async {
      SharedPreferences.setMockInitialValues({
        LoginPrefs.legacyPassword: 'secret123',
        LoginPrefs.rememberMe: false,
      });
      final prefs = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets()..value = 'x';
      expect(await loadSavedPassword(prefs, secrets: secrets), isNull);
      expect(prefs.getString(LoginPrefs.legacyPassword), isNull);
      expect(secrets.value, isNull);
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
