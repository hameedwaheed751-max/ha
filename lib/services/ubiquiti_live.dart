// النسخة الافتراضية (الويب): القراءة المباشرة للجهاز غير ممكنة في المتصفّح
// (حظر CORS + منع الشبكة الخاصة + الشهادة الموقّعة ذاتياً). الإصدار الفعلي في
// ubiquiti_live_io.dart يُستعمَل تلقائياً على أندرويد/سطح المكتب.
import 'device_live.dart';

export 'device_live.dart';

Future<DeviceLiveResult> fetchUbiquitiLive({
  required String host,
  required String username,
  required String password,
}) async {
  return const DeviceLiveResult(
    online: false,
    error:
        'القراءة المباشرة تعمل على تطبيق الأندرويد وأنت متصل بشبكة الشركة أو VPN.',
  );
}

Future<DeviceLiveResult> fetchMikrotikLive({
  required String host,
  required String username,
  required String password,
}) async {
  return const DeviceLiveResult(
    online: false,
    error:
        'القراءة المباشرة تعمل على تطبيق الأندرويد وأنت متصل بشبكة الشركة أو VPN.',
  );
}

Future<DeviceLiveResult> fetchMimosaLive({
  required String host,
  required String username,
  required String password,
}) async {
  return const DeviceLiveResult(
    online: false,
    error:
        'القراءة المباشرة تعمل على تطبيق الأندرويد وأنت متصل بشبكة الشركة أو VPN.',
  );
}

Future<({bool ok, String? error})> setMikrotikWireless({
  required String host,
  required String username,
  required String password,
  String interfaceId = '',
  String interfaceName = '',
  required Map<String, String> changes,
}) async {
  return (
    ok: false,
    error: 'تعديل إعدادات الجهاز يعمل على تطبيق الأندرويد وأنت على شبكة الشركة أو VPN.'
  );
}

Future<({bool ok, String? error})> setUbiquitiWireless({
  required String host,
  required String username,
  required String password,
  required Map<String, String> changes,
}) async {
  return (
    ok: false,
    error: 'تعديل إعدادات الجهاز يعمل على تطبيق الأندرويد وأنت على شبكة الشركة أو VPN.'
  );
}

Future<({bool ok, String? error})> rebootUbiquiti({
  required String host,
  required String username,
  required String password,
}) async {
  return (
    ok: false,
    error: 'إعادة التشغيل تعمل على تطبيق الأندرويد وأنت على شبكة الشركة أو VPN.'
  );
}

Future<DeviceLiveResult> fetchTendaLive({
  required String host,
  required String username,
  required String password,
}) async {
  return const DeviceLiveResult(
    online: false,
    error: 'قراءة أجهزة Tenda تعمل على تطبيق الأندرويد وأنت على شبكة الشركة أو VPN.',
  );
}

Future<DeviceLiveResult> fetchHuaweiLive({
  required String host,
  required String username,
  required String password,
}) async {
  return const DeviceLiveResult(
    online: false,
    error:
        'القراءة المباشرة تعمل على تطبيق الأندرويد وأنت متصل بشبكة الشركة أو VPN.',
  );
}

Future<({bool ok, String? error})> setHuaweiWifi({
  required String host,
  required String username,
  required String password,
  required String ssid,
  String? wifiPassword,
}) async {
  return (
    ok: false,
    error: 'تعديل إعدادات الجهاز يعمل على تطبيق الأندرويد وأنت على شبكة الشركة أو VPN.'
  );
}

Future<DeviceLiveResult> fetchTplinkLive({
  required String host,
  required String username,
  required String password,
}) async {
  return const DeviceLiveResult(
    online: false,
    error:
        'القراءة المباشرة تعمل على تطبيق الأندرويد وأنت متصل بشبكة الشركة أو VPN.',
  );
}

Future<({bool ok, String? error})> setTplinkWifi({
  required String host,
  required String username,
  required String password,
  required String ssid,
  String? wifiPassword,
}) async {
  return (
    ok: false,
    error: 'تعديل إعدادات الجهاز يعمل على تطبيق الأندرويد وأنت على شبكة الشركة أو VPN.'
  );
}

Future<DeviceLiveResult> checkDeviceOnline({
  required String host,
  int? port,
}) async {
  return const DeviceLiveResult(online: false, error: 'غير مدعوم على الويب');
}

Future<({bool ok, String? error})> rebootHuawei({
  required String host,
  required String username,
  required String password,
}) async {
  return (
    ok: false,
    error: 'إعادة تشغيل الجهاز تعمل على تطبيق الأندرويد وأنت على نفس الشبكة.'
  );
}

Future<({bool ok, String? error})> rebootTplink({
  required String host,
  required String username,
  required String password,
}) async {
  return (
    ok: false,
    error: 'إعادة تشغيل الجهاز تعمل على تطبيق الأندرويد وأنت على نفس الشبكة.'
  );
}

/// على الويب لا وصول للأجهزة.
class UbntLiveSession {
  UbntLiveSession({
    required this.host,
    required this.username,
    required this.password,
  });

  final String host;
  final String username;
  final String password;

  Future<DeviceLiveResult> poll() async => const DeviceLiveResult(
        online: false,
        error: 'القراءة المباشرة تعمل على تطبيق الأندرويد.',
      );

  void close() {}
}
