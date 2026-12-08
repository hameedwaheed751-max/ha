import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';

import '../models/network_device.dart';

/// قراءة/كتابة أجهزة شبكة الوكيل في Firebase.
///
/// • الأجهزة: `agents/{uid}/networkDevices/{id}` — يكتبها الوكيل.
/// • الحالة الحيّة: `agents/{uid}/networkDeviceStatus/{id}` — يكتبها السيرفر
///   فقط؛ التطبيق يقرأها. لذلك [deleteDevice] يحاول حذف الحالة لكنه لا يُفشل
///   إن منعته القواعد (السيرفر ينظّف الحالات اليتيمة).
///
/// [auth] و[database] قابلان للحقن كي تُختبر الخدمة بلا شبكة.
class NetworkDevicesService {
  NetworkDevicesService({this._auth, this._database});


  final FirebaseAuth? _auth;
  final FirebaseDatabase? _database;

  String get _uid {
    final uid = (_auth ?? FirebaseAuth.instance).currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      throw StateError('A signed-in Firebase user is required.');
    }
    return uid;
  }

  FirebaseDatabase get _db => _database ?? FirebaseDatabase.instance;

  DatabaseReference get _devicesRef => _db.ref('agents/$_uid/networkDevices');
  DatabaseReference get _statusRef =>
      _db.ref('agents/$_uid/networkDeviceStatus');

  /// كل أجهزة الوكيل مرتّبةً بالاسم. أي مدخل تالف يُتجاهل.
  Future<List<NetworkDevice>> loadDevices() async {
    final snapshot = await _devicesRef.get();
    final value = snapshot.value;
    if (value is! Map) return const [];
    final out = <NetworkDevice>[];
    value.forEach((key, raw) {
      final device = NetworkDevice.fromSnapshot('$key', raw);
      if (device != null) out.add(device);
    });
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  /// حالة كل جهاز بمعرّفه. الأجهزة التي لم تُفحص بعد لا تظهر هنا (تُعامَل
  /// كـ[NetworkDeviceStatus.unknown] في الواجهة).
  Future<Map<String, NetworkDeviceStatus>> loadStatuses() async {
    final snapshot = await _statusRef.get();
    final value = snapshot.value;
    if (value is! Map) return const {};
    final out = <String, NetworkDeviceStatus>{};
    value.forEach((key, raw) {
      out['$key'] = NetworkDeviceStatus.fromSnapshot(raw);
    });
    return out;
  }

  /// يضيف جهازاً جديداً (id فارغ) أو يحدّث جهازاً قائماً، ويرجع النسخة
  /// المحفوظة بمعرّفها وتواريخها. كلمة مرور الجهاز لا تُحفظ هنا — تبقى على
  /// الجهاز عبر [DeviceCredentialsStore] فقط.
  Future<NetworkDevice> saveDevice(NetworkDevice device) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (device.id.isEmpty) {
      final ref = _devicesRef.push();
      final created = device.copyWith(
        id: ref.key!,
        createdAt: now,
        updatedAt: now,
      );
      await ref.set(created.toMap());
      return created;
    }
    final updated = device.copyWith(updatedAt: now);
    await _devicesRef.child(device.id).update(updated.toMap());
    return updated;
  }

  Future<void> deleteDevice(String id) async {
    if (id.isEmpty) return;
    await _devicesRef.child(id).remove();
    try {
      await _statusRef.child(id).remove();
    } catch (_) {
      // الحالة يملكها السيرفر؛ تجاهل منع القواعد.
    }
  }
}
