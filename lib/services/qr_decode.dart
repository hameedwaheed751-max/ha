import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

/// يقرأ محتوى أول باركود QR في صورة (لقطة شاشة باركود الماستر مثلاً).
/// Dart خالص فيعمل على أندرويد والويب وويندوز. يرجع null إن لم يجد باركوداً
/// أو لم تكن البايتات صورة.
String? decodeQrFromImageBytes(Uint8List bytes) {
  img.Image? image;
  try {
    image = img.decodeImage(bytes);
  } catch (_) {
    return null;
  }
  if (image == null) return null;

  // الصور الكبيرة بطيئة وأحياناً أصعب للفكّ؛ نجرّب الأصل ثم نسخة مصغّرة.
  final candidates = <img.Image>[image];
  final longest = image.width > image.height ? image.width : image.height;
  if (longest > 1000) {
    candidates.insert(
      0,
      image.width >= image.height
          ? img.copyResize(image, width: 1000)
          : img.copyResize(image, height: 1000),
    );
  }

  for (final candidate in candidates) {
    final pixels = candidate
        .convert(numChannels: 4)
        .getBytes(order: img.ChannelOrder.abgr)
        .buffer
        .asInt32List();
    final source = RGBLuminanceSource(candidate.width, candidate.height, pixels);
    for (final bitmap in [
      BinaryBitmap(HybridBinarizer(source)),
      BinaryBitmap(GlobalHistogramBinarizer(source)),
    ]) {
      try {
        final text = QRCodeReader().decode(bitmap).text.trim();
        if (text.isNotEmpty) return text;
      } catch (_) {
        // لا باركود بهذه الطريقة — جرّب التالية.
      }
    }
  }
  return null;
}
