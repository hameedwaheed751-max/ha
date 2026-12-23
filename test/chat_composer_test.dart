import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/screens/chat_screen.dart';

Widget _host({
  required TextEditingController controller,
  double bottomInset = 0,
  bool sending = false,
  VoidCallback? onSend,
  VoidCallback? onPickImage,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: const Size(400, 800),
      padding: EdgeInsets.only(bottom: bottomInset),
      viewPadding: EdgeInsets.only(bottom: bottomInset),
    ),
    child: MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Column(
            children: [
              const Expanded(child: SizedBox()),
              ChatComposer(
                controller: controller,
                focusNode: FocusNode(),
                sending: sending,
                isDark: false,
                showTopBorder: true,
                onSend: onSend ?? () {},
                onPickImage: onPickImage ?? () {},
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('the send button stays above the system navigation bar', (
    tester,
  ) async {
    final controller = TextEditingController();
    await tester.pumpWidget(_host(controller: controller, bottomInset: 48));
    final send = tester.getRect(find.byTooltip('إرسال'));
    expect(send.bottom, lessThanOrEqualTo(800 - 48));
  });

  testWidgets('a long message grows the box up to five lines', (tester) async {
    final controller = TextEditingController();
    await tester.pumpWidget(_host(controller: controller));
    final oneLine = tester.getSize(find.byType(TextField)).height;

    controller.text = List.filled(8, 'سطر').join('\n');
    await tester.pump();
    final grown = tester.getSize(find.byType(TextField)).height;
    expect(grown, greaterThan(oneLine * 2));

    controller.text = List.filled(30, 'سطر').join('\n');
    await tester.pump();
    expect(tester.getSize(find.byType(TextField)).height, grown);
  });

  testWidgets('both buttons are labelled and disabled while sending', (
    tester,
  ) async {
    var sent = 0;
    var picked = 0;
    final controller = TextEditingController();
    await tester.pumpWidget(
      _host(
        controller: controller,
        onSend: () => sent++,
        onPickImage: () => picked++,
      ),
    );
    await tester.tap(find.byTooltip('إرسال'));
    await tester.tap(find.byTooltip('إرسال صورة'));
    expect((sent, picked), (1, 1));

    await tester.pumpWidget(
      _host(
        controller: controller,
        sending: true,
        onSend: () => sent++,
        onPickImage: () => picked++,
      ),
    );
    await tester.tap(find.byTooltip('إرسال'));
    await tester.tap(find.byTooltip('إرسال صورة'));
    expect((sent, picked), (1, 1));
  });
}
