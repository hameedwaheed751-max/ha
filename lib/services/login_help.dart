import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'trial_guard_service.dart' show TrialGuardService;

/// رقم واتساب الدعم لمن يواجه مشكلة بالدخول.
const supportWhatsappPhone = '07731163883';

Uri supportWhatsappUri() => Uri.https('wa.me', '/9647731163883', {
  'text': 'مرحباً، عندي مشكلة بالدخول إلى تطبيق وكيل نت',
});

/// خطأ يُعرض للوكيل كما هو.
class LoginHelpException implements Exception {
  const LoginHelpException(this.message);
  final String message;
  @override
  String toString() => message;
}

const _wrongCredentials = 'البريد الإلكتروني أو كلمة المرور غير صحيحة';
const _noInternet = 'لا يوجد اتصال بالإنترنت، تأكد من الشبكة وأعد المحاولة';
const _tooMany =
    'محاولات كثيرة خاطئة، انتظر بضع دقائق أو اضغط «نسيت كلمة المرور؟»';
const _notEmail =
    'أدخل البريد الإلكتروني الذي سجلت به (مثل name@gmail.com)، '
    'وليس اسم مستخدم الساس';

/// لوحة المفاتيح العربية قد تضيف علامات اتجاه أو مسافات لا تُرى.
String normalizeLoginEmail(String value) => value
    .replaceAll(RegExp(r'[\s\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]'), '')
    .toLowerCase();

String? validateLoginEmail(String? value) {
  final email = normalizeLoginEmail(value ?? '');
  if (email.isEmpty) return 'يرجى إدخال البريد الإلكتروني';
  final at = email.indexOf('@');
  if (at <= 0 || at == email.length - 1 || !email.substring(at).contains('.')) {
    return _notEmail;
  }
  return null;
}

String? _commonMessage(String code) => switch (code) {
  'network-request-failed' => _noInternet,
  'too-many-requests' => _tooMany,
  'user-disabled' => 'هذا الحساب موقوف، تواصل مع الإدارة',
  'invalid-email' => _notEmail,
  _ => null,
};

/// مفاتيح شاشة الدخول. كلمة المرور لم تعد تُحفظ: Firebase يحفظ الجلسة بنفسه.
abstract final class LoginPrefs {
  static const rememberMe = 'rememberMe';
  static const savedEmail = 'savedLoginEmail';
  static const lastSignedInEmail = 'lastSignedInEmail';

  /// كانت النسخ القديمة تحفظ كلمة المرور نصاً هنا.
  static const legacyPassword = 'savedLoginPassword';
}

Future<void> saveLoginPreferences(
  SharedPreferences prefs, {
  required String email,
  required bool remember,
}) async {
  await prefs.setBool(LoginPrefs.rememberMe, remember);
  if (remember) {
    await prefs.setString(LoginPrefs.savedEmail, email);
  } else {
    await prefs.remove(LoginPrefs.savedEmail);
  }
  await prefs.remove(LoginPrefs.legacyPassword);
  await prefs.setString(LoginPrefs.lastSignedInEmail, email);
}

Future<void> forgetSavedPassword(SharedPreferences prefs) =>
    prefs.remove(LoginPrefs.legacyPassword);

/// أول مشكلة في بيانات إنشاء الحساب، أو null إن صحّت كلها.
String? validateRegistration({
  required String name,
  required String phone,
  required String email,
  required String password,
  required String confirm,
}) {
  if (name.trim().isEmpty ||
      phone.trim().isEmpty ||
      email.trim().isEmpty ||
      password.isEmpty ||
      confirm.isEmpty) {
    return 'يرجى ملء جميع الحقول قبل إرسال الطلب';
  }
  final digits = TrialGuardService.normalizePhone(phone);
  if (digits.length != 10 || !digits.startsWith('7')) {
    return 'أدخل رقم موبايل صحيح مثل 07701234567';
  }
  final emailProblem = validateLoginEmail(email);
  if (emailProblem != null) return emailProblem;
  if (password.length < 6) return 'كلمة المرور ضعيفة، استخدم 6 أحرف على الأقل';
  if (password != confirm) return 'كلمتا المرور غير متطابقتين';
  return null;
}

/// رسالة أي خطأ حساب في التطبيق، لا في الدخول فقط.
String authErrorMessage(FirebaseAuthException error) {
  if (error.code == 'requires-recent-login') {
    return 'لأسباب أمنية سجّل الخروج ثم ادخل من جديد وأعد المحاولة';
  }
  if (error.code == 'weak-password' || error.code == 'email-already-in-use') {
    return registrationErrorMessage(error);
  }
  final login = loginErrorMessage(error);
  return login.startsWith('فشل تسجيل الدخول (')
      ? 'تعذر إتمام العملية (${error.code})'
      : login;
}

String loginErrorMessage(FirebaseAuthException error) {
  switch (error.code) {
    case 'invalid-credential':
    case 'wrong-password':
    case 'user-not-found':
    case 'INVALID_LOGIN_CREDENTIALS':
      return _wrongCredentials;
  }
  return _commonMessage(error.code) ?? 'فشل تسجيل الدخول (${error.code})';
}

/// [emailExisted]: البريد له حساب دخول سابق (مثل وكيل حذفت الإدارة بياناته)،
/// ففشل الدخول بكلمة المرور المكتوبة يعني أنها ليست كلمة مروره القديمة.
String registrationErrorMessage(
  FirebaseAuthException error, {
  bool emailExisted = false,
}) {
  final wrongPassword =
      error.code == 'invalid-credential' ||
      error.code == 'wrong-password' ||
      error.code == 'INVALID_LOGIN_CREDENTIALS';
  if (emailExisted && wrongPassword) {
    return 'هذا البريد مسجل سابقاً في وكيل نت. اكتب كلمة المرور القديمة لهذا '
        'البريد، أو ارجع إلى شاشة الدخول واضغط «نسيت كلمة المرور؟» لتعيين '
        'كلمة جديدة ثم أعد الاشتراك.';
  }
  if (error.code == 'weak-password') {
    return 'كلمة المرور ضعيفة، استخدم 6 أحرف على الأقل';
  }
  if (error.code == 'email-already-in-use') {
    return 'هذا البريد مسجل سابقاً في وكيل نت';
  }
  return _commonMessage(error.code) ?? 'تعذر إنشاء الحساب (${error.code})';
}

typedef PasswordResetSender = Future<void> Function(String email);

Future<void> firebasePasswordResetSender(String email) async {
  final auth = FirebaseAuth.instance;
  try {
    await auth.setLanguageCode('ar');
  } catch (_) {}
  await auth.sendPasswordResetEmail(email: email);
}

/// يرسل رابط إعادة التعيين ويرجع رسالة النجاح. البريد غير المسجل يعطي
/// الرسالة نفسها حتى لا تكشف الشاشة من له حساب.
Future<String> sendLoginPasswordReset(
  String rawEmail, {
  PasswordResetSender send = firebasePasswordResetSender,
}) async {
  final invalid = validateLoginEmail(rawEmail);
  if (invalid != null) throw LoginHelpException(invalid);
  final email = normalizeLoginEmail(rawEmail);
  try {
    await send(email);
  } on FirebaseAuthException catch (error) {
    if (error.code != 'user-not-found') {
      throw LoginHelpException(
        _commonMessage(error.code) ?? 'تعذر إرسال الرابط (${error.code})',
      );
    }
  }
  return 'إذا كان $email مسجلاً فسيصله رابط لتعيين كلمة مرور جديدة. '
      'تفقّد البريد الوارد ومجلد الرسائل غير المرغوب فيها (Spam).';
}

/// نافذة «نسيت كلمة المرور؟»: البريد المكتوب جاهز، والنتيجة رسالة أسفل الشاشة.
Future<void> showForgotPasswordDialog(
  BuildContext context, {
  required String initialEmail,
  PasswordResetSender send = firebasePasswordResetSender,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _ForgotPasswordDialog(initialEmail: initialEmail, send: send),
  );
  if (result != null) {
    messenger?.showSnackBar(
      SnackBar(content: Text(result), duration: const Duration(seconds: 8)),
    );
  }
}

class _ForgotPasswordDialog extends StatefulWidget {
  const _ForgotPasswordDialog({required this.initialEmail, required this.send});
  final String initialEmail;
  final PasswordResetSender send;

  @override
  State<_ForgotPasswordDialog> createState() => _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends State<_ForgotPasswordDialog> {
  late final _controller = TextEditingController(
    text: normalizeLoginEmail(widget.initialEmail),
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final message = await sendLoginPasswordReset(
        _controller.text,
        send: widget.send,
      );
      if (mounted) Navigator.of(context).pop(message);
    } on LoginHelpException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذر إرسال الرابط، أعد المحاولة');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('نسيت كلمة المرور؟'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('اكتب بريدك المسجل، وسيصلك رابط لتعيين كلمة مرور جديدة.'),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              keyboardType: TextInputType.emailAddress,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.email],
              decoration: InputDecoration(
                labelText: 'البريد الإلكتروني',
                border: const OutlineInputBorder(),
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _busy ? null : _submit(),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('إرسال الرابط'),
          ),
        ],
      ),
    );
  }
}
