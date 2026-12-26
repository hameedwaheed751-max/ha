import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/screens/site_visits_screen.dart';
import 'package:untitled/services/site_visits_service.dart';

void main() {
  // 26/12/2026 الساعة 23:30 بتوقيت بغداد = 20:30 UTC.
  final now = DateTime.utc(2026, 12, 26, 20, 30);

  test('reads today, this month and total in Baghdad time', () {
    final visits = SiteVisits.fromValue({
      'total': 40,
      'days': {'2026-12-26': 7, '2026-12-25': 5, '2026-11-30': 2},
      'months': {'2026-12': 30, '2026-11': 10},
    }, now);
    expect(visits.total, 40);
    expect(visits.today, 7);
    expect(visits.month, 30);
    expect(visits.lastDays.first, ('2026-12-26', 7));
    expect(visits.lastDays[1], ('2026-12-25', 5));
    expect(visits.lastDays.length, 14);
    expect(visits.lastDays.last, ('2026-12-13', 0));
  });

  test('just after midnight in Baghdad counts as the new day', () {
    final visits = SiteVisits.fromValue({
      'days': {'2026-12-27': 1},
    }, DateTime.utc(2026, 12, 26, 21, 5));
    expect(visits.today, 1);
  });

  test('no data yet reads as zeros', () {
    final visits = SiteVisits.fromValue(null, now);
    expect(visits.total, 0);
    expect(visits.today, 0);
    expect(visits.month, 0);
  });

  testWidgets('screen shows the three numbers', (tester) async {
    final controller = StreamController<SiteVisits>();
    addTearDown(controller.close);
    await tester.pumpWidget(
      MaterialApp(home: SiteVisitsScreen(stream: controller.stream)),
    );
    controller.add(
      SiteVisits.fromValue({
        'total': 1240,
        'days': {'2026-12-26': 7},
        'months': {'2026-12': 300},
      }, now),
    );
    await tester.pump();
    expect(find.text('زيارات موقع التطبيقين'), findsOneWidget);
    expect(find.text('1,240'), findsOneWidget);
    expect(find.text('300'), findsOneWidget);
    expect(find.text('7'), findsWidgets);
  });

  testWidgets('a load error offers a retry', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SiteVisitsScreen(
          streamFactory: () {
            calls++;
            return Stream<SiteVisits>.error('permission-denied');
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.text('تعذّر تحميل الزيارات'), findsOneWidget);
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pump();
    expect(calls, 2);
  });
}
