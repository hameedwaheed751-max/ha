import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/widgets/signal_bar.dart';

void main() {
  test('امتلاء العمود حسب الإشارة', () {
    expect(signalBarLevel(-90), 0);
    expect(signalBarLevel(-40), 1);
    expect(signalBarLevel(-65), closeTo(0.5, 0.001));
    expect(signalBarLevel(-120), 0);
  });

  testWidgets('العمود يمتلئ بالألوان والرقم بجانبه', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SignalBar(dbm: -65))),
    );
    expect(find.text('\u200E-65 dBm'), findsOneWidget);
    final boxes = tester
        .widgetList<Container>(
          find.descendant(
            of: find.byKey(const Key('signal-bar')),
            matching: find.byType(Container),
          ),
        )
        .map((c) => (c.decoration as BoxDecoration).color)
        .toList();
    expect(boxes.length, SignalBar.segments);
    expect(boxes.first, SignalBar.segmentColor(0));
    expect(boxes.where((c) => c == Colors.grey.shade300).length, 6);
  });
}
