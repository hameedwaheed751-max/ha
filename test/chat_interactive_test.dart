import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/models.dart';
import 'package:untitled/screens/chat_screen.dart';
import 'package:untitled/services/chat_extras.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('الضغط على الرابط يفتحه', (tester) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      _host(
        ChatLinkText(
          text: 'الموقع https://wakeelnet.web.app',
          style: const TextStyle(fontSize: 15),
          linkColor: Colors.blue,
          opener: (uri) async {
            opened.add(uri);
            return true;
          },
        ),
      ),
    );
    final rich = tester.widget<RichText>(find.byType(RichText).first);
    expect(rich.text.toPlainText(), 'الموقع https://wakeelnet.web.app');
    await tester.tapOnText(find.textRange.ofSubstring('wakeelnet'));
    await tester.pump();
    expect(opened.single.toString(), 'https://wakeelnet.web.app');
    expect(find.text('تعذّر فتح الرابط'), findsNothing);
  });

  testWidgets('رابط لا يُفتح يُظهر رسالة', (tester) async {
    await tester.pumpWidget(
      _host(
        ChatLinkText(
          text: 'www.example.com',
          style: const TextStyle(fontSize: 15),
          linkColor: Colors.blue,
          opener: (_) async => false,
        ),
      ),
    );
    await tester.tapOnText(find.textRange.ofSubstring('example'));
    await tester.pump();
    expect(find.text('تعذّر فتح الرابط'), findsOneWidget);
  });

  testWidgets('نص بلا روابط يبقى نصاً عادياً', (tester) async {
    await tester.pumpWidget(
      _host(
        const ChatLinkText(
          text: 'مرحبا',
          style: TextStyle(fontSize: 15),
          linkColor: Colors.blue,
        ),
      ),
    );
    expect(find.text('مرحبا'), findsOneWidget);
  });

  testWidgets('شريط التفاعلات يعرض العدد ويستجيب للضغط', (tester) async {
    final tapped = <String>[];
    await tester.pumpWidget(
      _host(
        ChatReactionsBar(
          reactions: const [ReactionCount('👍', 2), ReactionCount('❤️', 1)],
          mine: '👍',
          onMine: false,
          isDark: false,
          onTap: tapped.add,
        ),
      ),
    );
    expect(find.text('👍 2'), findsOneWidget);
    expect(find.text('❤️ 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reaction-chip-❤️')));
    expect(tapped, ['❤️']);
  });

  group('مزامنة الإضافات', () {
    tearDown(() {
      AppStore.applyChatReactionsPayload(null);
      AppStore.applyChatSeenPayload(null);
      AppStore.applyChatTypingPayload(null);
    });

    test('التفاعلات تُقرأ وتُهمل القيم الغريبة', () {
      AppStore.applyChatReactionsPayload({
        'm1': {'u1': '👍', 'u2': '❤️', 'u3': 'bad', 'u4': 5},
        'm2': 'x',
        'm3': {'u1': 'bad'},
      });
      expect(AppStore.chatReactions.keys, ['m1']);
      expect(AppStore.chatReactions['m1'], {'u1': '👍', 'u2': '❤️'});
    });

    test('المشاهدات تُقرأ من نص التاريخ', () {
      AppStore.applyChatSeenPayload({
        'a': '2027-01-01T10:00:00.000',
        'b': 'bad',
        'c': 3,
      });
      expect(AppStore.chatSeenByUid.keys, ['a']);
    });

    test('حالة الكتابة تبقى بوقت وصولها ما لم يحدّثها الكاتب', () {
      final t0 = DateTime(2027, 1, 1, 12);
      AppStore.applyChatTypingPayload({
        'a': {'name': 'أحمد', 'at': 100},
      }, now: t0);
      final later = t0.add(const Duration(seconds: 5));
      AppStore.applyChatTypingPayload({
        'a': {'name': 'أحمد', 'at': 100},
        'b': {'name': 'سارة', 'at': 50},
      }, now: later);
      expect(AppStore.chatTyping['a']!.receivedAt, t0);
      expect(AppStore.chatTyping['b']!.receivedAt, later);

      AppStore.applyChatTypingPayload({
        'a': {'name': 'أحمد', 'at': 200},
      }, now: later);
      expect(AppStore.chatTyping['a']!.receivedAt, later);
      expect(AppStore.chatTyping.containsKey('b'), isFalse);
      expect(
        typingLabel(
          AppStore.chatTyping,
          myUid: 'me',
          now: later.add(const Duration(seconds: 2)),
        ),
        'أحمد يكتب الآن…',
      );
    });
  });
}
