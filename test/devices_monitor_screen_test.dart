import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models/network_device.dart';
import 'package:untitled/screens/devices_monitor_screen.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    );

void main() {
  const devices = [
    NetworkDevice(
      id: 'd1',
      name: 'لنك البرج',
      type: NetworkDeviceType.link,
      host: '10.0.0.1',
    ),
    NetworkDevice(
      id: 'd2',
      name: 'سكتر الحي',
      type: NetworkDeviceType.sector,
      host: '10.0.0.2',
    ),
    NetworkDevice(
      id: 'd3',
      name: 'بث جديد',
      type: NetworkDeviceType.cpe,
      host: '10.0.0.3',
    ),
  ];

  testWidgets('shows devices with their status text', (tester) async {
    final statuses = {
      'd1': const NetworkDeviceStatus(online: true, latencyMs: 8),
      'd2': const NetworkDeviceStatus(online: false),
      // d3 has no status → unknown.
    };
    await tester.pumpWidget(_wrap(DevicesMonitorScreen(
      initialDevices: devices,
      initialStatuses: statuses,
    )));
    await tester.pumpAndSettle();

    expect(find.text('لنك البرج'), findsOneWidget);
    expect(find.text('سكتر الحي'), findsOneWidget);
    expect(find.text('بث جديد'), findsOneWidget);
    expect(find.textContaining('متصل · 8ms'), findsOneWidget);
    expect(find.textContaining('غير متصل'), findsWidgets);
    expect(find.textContaining('بانتظار الفحص'), findsOneWidget);
  });

  testWidgets('summary counts online/offline/unknown', (tester) async {
    final statuses = {
      'd1': const NetworkDeviceStatus(online: true, latencyMs: 8),
      'd2': const NetworkDeviceStatus(online: false),
    };
    await tester.pumpWidget(_wrap(DevicesMonitorScreen(
      initialDevices: devices,
      initialStatuses: statuses,
    )));
    await tester.pumpAndSettle();

    expect(find.text('متصل'), findsWidgets);
    expect(find.text('غير متصل'), findsWidgets);
    expect(find.text('غير مفحوص'), findsOneWidget);
  });

  testWidgets('filter chips narrow the list by type', (tester) async {
    await tester.pumpWidget(_wrap(const DevicesMonitorScreen(
      initialDevices: devices,
      initialStatuses: {},
    )));
    await tester.pumpAndSettle();

    // All three visible initially.
    expect(find.text('لنك البرج'), findsOneWidget);
    expect(find.text('سكتر الحي'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'سكتر'));
    await tester.pumpAndSettle();

    expect(find.text('سكتر الحي'), findsOneWidget);
    expect(find.text('لنك البرج'), findsNothing);
  });

  testWidgets('empty state when no devices', (tester) async {
    await tester.pumpWidget(_wrap(const DevicesMonitorScreen(
      initialDevices: [],
      initialStatuses: {},
    )));
    await tester.pumpAndSettle();

    expect(find.textContaining('لا توجد أجهزة'), findsOneWidget);
    expect(find.widgetWithText(FloatingActionButton, 'إضافة جهاز'),
        findsOneWidget);
  });

  testWidgets('tapping add opens the device form', (tester) async {
    await tester.pumpWidget(_wrap(const DevicesMonitorScreen(
      initialDevices: devices,
      initialStatuses: {},
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FloatingActionButton, 'إضافة جهاز'));
    await tester.pumpAndSettle();

    expect(find.text('اسم الجهاز'), findsOneWidget);
    expect(find.text('العنوان (IP)'), findsOneWidget);
  });
}
