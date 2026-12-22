import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/login_help.dart';

FirebaseAuthException _auth(String code) => FirebaseAuthException(code: code);

void main() {
  group('normalizeLoginEmail', () {
    test('يحذف المسافات وعلامات الاتجاه ويصغّر الحروف', () {
      expect(
        normalizeLoginEmail(' \u200fAli.Agent@Gmail.com \u200e'),
        'ali.agent@gmail.com',
      );
      expect(normalizeLoginEmail('ali agent@gmail.com'), 'aliagent@gmail.com');
    });
  });

  group('validateLoginEmail', () {
    test('الفارغ يطلب البريد', () {
      expect(validateLoginEmail('  '), 'يرجى إدخال البريد الإلكتروني');
    });
    test('اسم مستخدم بلا @ يشرح أن المطلوب البريد', () {
      expect(validateLoginEmail('ali_sas'), contains('وليس اسم مستخدم الساس'));
    });
    test('البريد الصحيح مقبول', () {
      expect(validateLoginEmail('ali@gmail.com'), isNull);
    });
  });

  group('loginErrorMessage', () {
    test('كلمة مرور خاطئة', () {
      for (final code in ['invalid-credential', 'wrong-password', 'user-not-found']) {
        expect(
          loginErrorMessage(_auth(code)),
          'البريد الإلكتروني أو كلمة المرور غير صحيحة',
        );
      }
    });
    test('لا إنترنت', () {
      expect(
        loginErrorMessage(_auth('network-request-failed')),
        contains('لا يوجد اتصال بالإنترنت'),
      );
    });
    test('محاولات كثيرة', () {
      expect(
        loginErrorMessage(_auth('too-many-requests')),
        contains('محاولات كثيرة'),
      );
    });
    test('حساب موقوف', () {
      expect(loginErrorMessage(_auth('user-disabled')), contains('موقوف'));
    });
    test('خطأ غير معروف يذكر رمزه', () {
      expect(loginErrorMessage(_auth('weird-code')), contains('weird-code'));
    });
  });

  group('registrationErrorMessage', () {
    test('بريد مسجل سابقاً بكلمة مرور أخرى يوجّه للقديمة أو للاستعادة', () {
      final message = registrationErrorMessage(
        _auth('invalid-credential'),
        emailExisted: true,
      );
      expect(message, contains('هذا البريد مسجل سابقاً'));
      expect(message, contains('نسيت كلمة المرور'));
    });
    test('كلمة مرور ضعيفة', () {
      expect(
        registrationErrorMessage(_auth('weak-password')),
        contains('6 أحرف'),
      );
    });
    test('لا يقول «تعذر الاتصال» لخطأ ليس اتصالاً', () {
      expect(
        registrationErrorMessage(_auth('invalid-email')),
        isNot(contains('تعذر الاتصال')),
      );
    });
  });

  group('sendLoginPasswordReset', () {
    test('يرسل للبريد بعد تنظيفه', () async {
      final sent = <String>[];
      final message = await sendLoginPasswordReset(
        ' Ali@Gmail.com ',
        send: (email) async => sent.add(email),
      );
      expect(sent, ['ali@gmail.com']);
      expect(message, contains('ali@gmail.com'));
      expect(message, contains('غير المرغوب'));
    });
    test('بريد غير مسجل يعطي الرسالة نفسها حتى لا يُكشف من سجل', () async {
      final ok = await sendLoginPasswordReset(
        'a@b.com',
        send: (_) async {},
      );
      final missing = await sendLoginPasswordReset(
        'a@b.com',
        send: (_) async => throw _auth('user-not-found'),
      );
      expect(missing, ok);
    });
    test('بريد غير صالح يرفض دون إرسال', () async {
      var called = false;
      expect(
        () => sendLoginPasswordReset('ali', send: (_) async => called = true),
        throwsA(isA<LoginHelpException>()),
      );
      expect(called, isFalse);
    });
    test('لا إنترنت يرمي رسالة واضحة', () async {
      await expectLater(
        sendLoginPasswordReset(
          'a@b.com',
          send: (_) async => throw _auth('network-request-failed'),
        ),
        throwsA(
          isA<LoginHelpException>().having(
            (e) => e.message,
            'message',
            contains('لا يوجد اتصال'),
          ),
        ),
      );
    });
  });

  group('showForgotPasswordDialog', () {
    testWidgets('يفتح بالبريد المكتوب ويرسل ويعرض النتيجة', (tester) async {
      final sent = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showForgotPasswordDialog(
                  context,
                  initialEmail: 'ali@gmail.com',
                  send: (email) async => sent.add(email),
                ),
                child: const Text('نسيت كلمة المرور؟'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('نسيت كلمة المرور؟'));
      await tester.pumpAndSettle();
      expect(find.text('ali@gmail.com'), findsOneWidget);
      await tester.tap(find.text('إرسال الرابط'));
      await tester.pumpAndSettle();
      expect(sent, ['ali@gmail.com']);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('غير المرغوب'), findsOneWidget);
    });

    testWidgets('بريد غير صالح يبقي النافذة ويعرض الخطأ', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showForgotPasswordDialog(
                  context,
                  initialEmail: 'ali_sas',
                  send: (_) async {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إرسال الرابط'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('وليس اسم مستخدم الساس'), findsOneWidget);
    });
  });
}
