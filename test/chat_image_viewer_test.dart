import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/screens/chat_screen.dart';

void main() {
  testWidgets('the opened image fills the screen, not a small frame', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openChatImage(context, 'https://x/y.jpg'),
            child: const Text('افتح'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('افتح'));
    await tester.pumpAndSettle();

    // منطقة التكبير تملأ كل ما تحت شريط العنوان.
    final viewer = tester.getSize(find.byType(InteractiveViewer));
    expect(viewer.width, 400);
    expect(viewer.height, greaterThan(800 - kToolbarHeight - 30));

    // والصورة تُمدّ إلى منطقة العرض كاملة بنسبتها.
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.width, double.infinity);
    expect(image.height, double.infinity);
    expect(image.fit, BoxFit.contain);
  });
}
