import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:untitled/models.dart';
import 'package:untitled/services/product_service.dart';

/// رافع وهمي يسجّل ما وصله ويعيد النتيجة المحددة.
class _FakeUploader implements ProductImageUploader {
  _FakeUploader(this.result);
  final ImageUploadResult result;
  String? contentType;
  int calls = 0;

  @override
  Future<ImageUploadResult> upload(
    Uint8List bytes, {
    required String contentType,
  }) async {
    calls++;
    this.contentType = contentType;
    return result;
  }

  @override
  Future<void> delete(String url) async {}
}

final _jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4]);
final _png = Uint8List.fromList([
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
]);
final _webp = Uint8List.fromList([
  ...'RIFF'.codeUnits,
  0x1a,
  0,
  0,
  0,
  ...'WEBP'.codeUnits,
  0,
  0,
]);

XFile _file(Uint8List bytes, [String name = 'a.jpg']) =>
    XFile.fromData(bytes, name: name);

void main() {
  late ProductImageUploader original;
  setUp(() => original = AppStore.chatImageUploader);
  tearDown(() => AppStore.chatImageUploader = original);

  test('image type comes from the bytes, not the file name', () {
    expect(chatImageContentType(_jpeg), 'image/jpeg');
    expect(chatImageContentType(_png), 'image/png');
    expect(chatImageContentType(_webp), 'image/webp');
    expect(
      chatImageContentType(Uint8List.fromList('GIF89a'.codeUnits)),
      isNull,
    );
    expect(chatImageContentType(Uint8List(0)), isNull);
  });

  test('a chat image goes to the gateway with its real type', () async {
    final fake = _FakeUploader(
      const ImageUploadResult(
        'https://netagentiraq.duckdns.org/uploads/u/x.png',
      ),
    );
    AppStore.chatImageUploader = fake;
    final result = await AppStore.uploadChatImage(_file(_png, 'photo.jpg'));
    expect(result.url, 'https://netagentiraq.duckdns.org/uploads/u/x.png');
    expect(result.error, isNull);
    expect(fake.contentType, 'image/png');
  });

  test('a rate-limited upload tells the agent to wait', () async {
    AppStore.chatImageUploader = _FakeUploader(
      const ImageUploadResult(null, rateLimited: true),
    );
    final result = await AppStore.uploadChatImage(_file(_jpeg));
    expect(result.url, isNull);
    expect(result.error, contains('انتظر'));
  });

  test('a failed upload gives a plain message', () async {
    AppStore.chatImageUploader = _FakeUploader(const ImageUploadResult(null));
    final result = await AppStore.uploadChatImage(_file(_jpeg));
    expect(result.url, isNull);
    expect(result.error, 'تعذر رفع الصورة، تحقق من الإنترنت وحاول مجدداً');
  });

  test(
    'an unsupported or oversized file is refused before uploading',
    () async {
      final fake = _FakeUploader(const ImageUploadResult('https://x/y'));
      AppStore.chatImageUploader = fake;

      final gif = await AppStore.uploadChatImage(
        _file(Uint8List.fromList('GIF89a....'.codeUnits), 'a.gif'),
      );
      expect(gif.error, contains('JPG'));

      final big = Uint8List(AppStore.chatImageMaxBytes + 1)..setAll(0, _jpeg);
      final tooBig = await AppStore.uploadChatImage(_file(big));
      expect(tooBig.error, contains('كبيرة'));

      expect(fake.calls, 0);
    },
  );
}
