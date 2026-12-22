import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/widgets/agent_whatsapp_button.dart';

Widget _host(Widget child) => MaterialApp(
  home: Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  test('local Iraqi numbers become a wa.me chat link', () {
    expect(
      agentWhatsappUri('0770 123 4567').toString(),
      'https://wa.me/9647701234567',
    );
    expect(
      agentWhatsappUri('+964 770 123 4567').toString(),
      'https://wa.me/9647701234567',
    );
    expect(agentWhatsappUri(''), isNull);
    expect(agentWhatsappUri('12345'), isNull);
  });

  testWidgets('tapping مراسلة opens the agent chat in WhatsApp', (
    tester,
  ) async {
    Uri? opened;
    await tester.pumpWidget(
      _host(
        AgentWhatsappButton(
          phone: '07701234567',
          open: (uri) async {
            opened = uri;
            return true;
          },
        ),
      ),
    );

    expect(find.text('مراسلة'), findsOneWidget);
    await tester.tap(find.text('مراسلة'));
    await tester.pump();

    expect(opened.toString(), 'https://wa.me/9647701234567');
  });

  testWidgets('without a valid number the button is disabled', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      _host(
        AgentWhatsappButton(
          phone: '—',
          open: (uri) async {
            calls++;
            return true;
          },
        ),
      ),
    );

    await tester.tap(find.text('مراسلة'), warnIfMissed: false);
    await tester.pump();

    expect(calls, 0);
    final button = tester.widget<TextButton>(
      find.ancestor(of: find.text('مراسلة'), matching: find.byWidgetPredicate((w) => w is TextButton)),
    );
    expect(button.onPressed, isNull);
  });
}
