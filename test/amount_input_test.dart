import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/amount_input.dart';

TextEditingValue _type(String text, [int? cursor]) {
  return const GroupedAmountFormatter().formatEditUpdate(
    TextEditingValue.empty,
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: cursor ?? text.length),
    ),
  );
}

void main() {
  test('groups thousands with commas', () {
    expect(_type('35000').text, '35,000');
    expect(_type('1000000').text, '1,000,000');
    expect(_type('999').text, '999');
    expect(_type('0').text, '0');
    expect(_type('').text, '');
  });

  test('converts Arabic digits and drops stray characters', () {
    expect(_type('٣٥٠٠٠').text, '35,000');
    expect(_type('35,0000').text, '350,000');
    expect(_type('12a3').text, '123');
  });

  test('keeps the cursor before the same digits', () {
    // المؤشر بعد «3» في 3|5000 يبقى بعد «3» في 3|5,000.
    final value = _type('35000', 1);
    expect(value.text, '35,000');
    expect(value.selection.baseOffset, 1);
    final end = _type('35000');
    expect(end.selection.baseOffset, 6);
  });

  test('format and parse round trip', () {
    expect(formatGroupedAmount(35000), '35,000');
    expect(formatGroupedAmount(0), '0');
    expect(parseGroupedAmount('35,000'), 35000);
    expect(parseGroupedAmount('٣٥,٠٠٠'), 35000);
    expect(parseGroupedAmount('0'), 0);
    expect(parseGroupedAmount(''), isNull);
    expect(parseGroupedAmount('  '), isNull);
  });
}
