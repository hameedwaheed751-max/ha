import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/services/login_help.dart';

void main() {
  late SharedPreferences prefs;
  final base = DateTime(2026, 12, 29, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('بلا استعمال سابق لا يدخل مباشرة', () {
    expect(LoginGrace.isFresh(prefs, now: base), isFalse);
  });

  test('يدخل مباشرة خلال 30 دقيقة من آخر استعمال', () async {
    await LoginGrace.touch(prefs, now: base);
    expect(
      LoginGrace.isFresh(prefs, now: base.add(const Duration(minutes: 29))),
      isTrue,
    );
  });

  test('بعد 30 دقيقة يطلب تسجيل الدخول', () async {
    await LoginGrace.touch(prefs, now: base);
    expect(
      LoginGrace.isFresh(prefs, now: base.add(const Duration(minutes: 31))),
      isFalse,
    );
  });

  test('الاستعمال الجديد يجدد المهلة', () async {
    await LoginGrace.touch(prefs, now: base);
    await LoginGrace.touch(prefs, now: base.add(const Duration(minutes: 25)));
    expect(
      LoginGrace.isFresh(prefs, now: base.add(const Duration(minutes: 50))),
      isTrue,
    );
  });

  test('وقت في المستقبل (تغيير ساعة الجهاز) لا يُعدّ مهلة', () async {
    await LoginGrace.touch(prefs, now: base.add(const Duration(hours: 5)));
    expect(LoginGrace.isFresh(prefs, now: base), isFalse);
  });

  test('المسح يلغي المهلة', () async {
    await LoginGrace.touch(prefs, now: base);
    await LoginGrace.clear(prefs);
    expect(LoginGrace.isFresh(prefs, now: base), isFalse);
  });

  testWidgets('الخروج إلى الخلفية يسجّل وقت الاستعمال للمسجّل فقط', (
    tester,
  ) async {
    var signedIn = false;
    final observer = LoginGraceObserver(
      isSignedIn: () => signedIn,
      now: () => base,
    );
    observer.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.pump();
    expect(LoginGrace.isFresh(prefs, now: base), isFalse);

    signedIn = true;
    observer.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(LoginGrace.isFresh(prefs, now: base), isTrue);
  });
}
