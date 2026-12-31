import 'package:flutter/services.dart';

const _arabicDigits = '٠١٢٣٤٥٦٧٨٩';
const _persianDigits = '۰۱۲۳۴۵۶۷۸۹';

String _westernDigit(String char) {
  final a = _arabicDigits.indexOf(char);
  if (a >= 0) return '$a';
  final f = _persianDigits.indexOf(char);
  if (f >= 0) return '$f';
  return char;
}

String _group(String digits) {
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

/// مبلغ صحيح بفواصل المراتب: 35,000.
String formatGroupedAmount(double value) => _group(value.round().toString());

/// يقرأ مبلغاً مكتوباً بفواصل أو بأرقام عربية؛ الخانة الفارغة تعطي null.
double? parseGroupedAmount(String raw) {
  final digits = raw.split('').map(_westernDigit).where(_isDigit).join();
  if (digits.isEmpty) return null;
  return double.tryParse(digits);
}

bool _isDigit(String c) => c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;

/// يحوّل الأرقام العربية ويحذف غير الأرقام ويضع فاصلة كل ثلاث مراتب،
/// والمؤشر يبقى أمام الأرقام نفسها.
class GroupedAmountFormatter extends TextInputFormatter {
  const GroupedAmountFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final chars = newValue.text.split('').map(_westernDigit).toList();
    final cursor = newValue.selection.baseOffset.clamp(0, chars.length);
    var digitsBeforeCursor = 0;
    final digits = StringBuffer();
    for (var i = 0; i < chars.length; i++) {
      if (!_isDigit(chars[i])) continue;
      digits.write(chars[i]);
      if (i < cursor) digitsBeforeCursor++;
    }
    final text = _group(digits.toString());
    var offset = 0;
    var seen = 0;
    while (offset < text.length && seen < digitsBeforeCursor) {
      if (text[offset] != ',') seen++;
      offset++;
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
  }
}
