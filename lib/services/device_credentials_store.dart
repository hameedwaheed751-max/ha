import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// يحفظ كلمة مرور دخول الجهاز **على هذا الجهاز فقط** (تخزين آمن — Keystore على
/// أندرويد). لا تُرفَع للسحابة إطلاقاً؛ يستعملها التطبيق لقراءة الجهاز مباشرةً.
class DeviceCredentialsStore {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  static String _key(String deviceId) => 'device_pw_$deviceId';

  static Future<void> setPassword(String deviceId, String password) async {
    if (deviceId.isEmpty) return;
    try {
      await _storage.write(key: _key(deviceId), value: password);
    } catch (_) {
      // تجاهل أعطال التخزين الآمن (نادرة).
    }
  }

  static Future<String?> getPassword(String deviceId) async {
    if (deviceId.isEmpty) return null;
    try {
      return await _storage.read(key: _key(deviceId));
    } catch (_) {
      return null;
    }
  }

  static Future<bool> hasPassword(String deviceId) async {
    final v = await getPassword(deviceId);
    return v != null && v.isNotEmpty;
  }

  static Future<void> deletePassword(String deviceId) async {
    if (deviceId.isEmpty) return;
    try {
      await _storage.delete(key: _key(deviceId));
    } catch (_) {
      // تجاهل.
    }
  }
}
