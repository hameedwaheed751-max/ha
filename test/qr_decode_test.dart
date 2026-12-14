import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:untitled/services/qr_decode.dart';
import 'package:zxing2/qrcode.dart';

/// يرسم باركود [text] داخل «لقطة شاشة» بيضاء أكبر منه (كما يرفعها الوكيل).
Uint8List screenshotWithQr(String text, {int canvas = 900, int scale = 8}) {
  final matrix = Encoder.encode(text, ErrorCorrectionLevel.m).matrix!;
  final image = img.Image(width: canvas, height: canvas * 2);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  final ox = (canvas - matrix.width * scale) ~/ 2;
  final oy = canvas ~/ 2;
  for (var x = 0; x < matrix.width; x++) {
    for (var y = 0; y < matrix.height; y++) {
      if (matrix.get(x, y) == 1) {
        img.fillRect(image,
            x1: ox + x * scale,
            y1: oy + y * scale,
            x2: ox + x * scale + scale - 1,
            y2: oy + y * scale + scale - 1,
            color: img.ColorRgb8(0, 0, 0));
      }
    }
  }
  return img.encodePng(image);
}

void main() {
  test('يقرأ محتوى باركود الماستر من لقطة شاشة', () {
    const payload = '00020101021226QIPAY-7012345678901234';
    expect(decodeQrFromImageBytes(screenshotWithQr(payload)), payload);
  });

  test('يقرأ باركوداً من صورة كبيرة (كاميرا/شاشة عالية الدقة)', () {
    const payload = 'https://qi.iq/pay/7012345678901234';
    expect(
        decodeQrFromImageBytes(screenshotWithQr(payload, canvas: 2400, scale: 24)),
        payload);
  });

  test('صورة بلا باركود → null', () {
    final blank = img.Image(width: 400, height: 400);
    img.fill(blank, color: img.ColorRgb8(255, 255, 255));
    expect(decodeQrFromImageBytes(img.encodePng(blank)), isNull);
  });

  test('بايتات ليست صورة → null', () {
    expect(decodeQrFromImageBytes(Uint8List.fromList([1, 2, 3, 4])), isNull);
  });
}
