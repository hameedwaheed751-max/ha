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

Future<DeviceLiveResult> checkDeviceOnline({
  required String host,
  int? port,
}) async {
  return const DeviceLiveResult(online: false, error: 'غير مدعوم على الويب');
}
