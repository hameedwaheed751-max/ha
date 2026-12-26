import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// تخزين آمن في الذاكرة للاختبارات. بلا هذا يبقى طلب القناة بلا رد داخل
/// testWidgets، فلا تكتمل الشاشات التي تقرأ كلمات المرور.
Map<String, String> installFakeSecureStorage() {
  final store = <String, String>{};
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final args = (call.arguments as Map?) ?? const {};
          final key = args['key'] as String?;
          switch (call.method) {
            case 'read':
              return store[key];
            case 'write':
              store[key!] = args['value'] as String;
              return null;
            case 'delete':
              store.remove(key);
              return null;
            case 'deleteAll':
              store.clear();
              return null;
            case 'containsKey':
              return store.containsKey(key);
            case 'readAll':
              return Map<String, String>.from(store);
          }
          return null;
        },
      );
  return store;
}
