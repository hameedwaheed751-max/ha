import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:untitled/earthlink_reseller_service.dart';
import 'package:untitled/models.dart';
import 'package:untitled/services/sync_merge.dart';

EarthlinkListUser _user({
  String name = 'أحمد علي',
  String mobile = '07700000001',
}) => EarthlinkListUser(
  userId: 'u1',
  name: name,
  planName: 'Fiber 35',
  status: 'Active',
  expiration: '2027-02-01',
  mobile: mobile,
);

void main() {
  group('syncedField', () {
    test('المصدر فارغ: يبقى ما في التطبيق', () {
      expect(
        syncedField(local: '0770', remote: '', lastRemote: '0780'),
        '0770',
      );
    });

    test('لم يتغير في المصدر: يبقى تعديل التطبيق', () {
      expect(
        syncedField(local: '0771', remote: '0770', lastRemote: '0770'),
        '0771',
      );
    });

    test('تغيّر في المصدر: يؤخذ الجديد', () {
      expect(
        syncedField(local: '0771', remote: '0790', lastRemote: '0770'),
        '0790',
      );
    });

    test('بلا مرجع سابق: يبقى ما في التطبيق إن لم يكن فارغاً', () {
      expect(
        syncedField(local: '0771', remote: '0770', lastRemote: null),
        '0771',
      );
      expect(syncedField(local: '', remote: '0770', lastRemote: null), '0770');
    });
  });

  group('مزامنة إيرثلنك', () {
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      AppStore.subscribers.clear();
    });
    tearDown(AppStore.subscribers.clear);

    test('تعديل الهاتف والاسم في التطبيق يبقى بعد المزامنة', () async {
      final service = EarthlinkResellerService(username: '', password: '');
      await service.syncSubscribers([_user()]);
      final s = AppStore.subscribers.single;
      expect(s.phone, '07700000001');

      s
        ..phone = '07811111111'
        ..name = 'أحمد علي حسن';
      await service.syncSubscribers([_user()]);
      expect(s.phone, '07811111111');
      expect(s.name, 'أحمد علي حسن');

      // هاتف فارغ في الساس لا يمسح رقم التطبيق.
      await service.syncSubscribers([_user(mobile: '')]);
      expect(s.phone, '07811111111');

      // تغيير في الساس نفسه يصل.
      await service.syncSubscribers([_user(mobile: '07922222222')]);
      expect(s.phone, '07922222222');
      expect(s.type, 'Fiber 35');
      service.dispose();
    });
  });
}
