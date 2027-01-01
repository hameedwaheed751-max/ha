import 'package:flutter_test/flutter_test.dart';
import 'package:untitled/services/chat_extras.dart';

void main() {
  group('splitChatLinks', () {
    test('نص بلا روابط يبقى قطعة واحدة', () {
      final parts = splitChatLinks('مرحبا بالجميع');
      expect(parts.length, 1);
      expect(parts.single.url, isNull);
      expect(parts.single.text, 'مرحبا بالجميع');
    });

    test('يفصل رابط https عن النص حوله', () {
      final parts = splitChatLinks('افتح https://example.com/a?b=1 الآن');
      expect(parts.map((p) => p.text).toList(), [
        'افتح ',
        'https://example.com/a?b=1',
        ' الآن',
      ]);
      expect(parts[1].url, 'https://example.com/a?b=1');
      expect(parts[0].url, isNull);
      expect(parts[2].url, isNull);
    });

    test('رابط www يُفتح بـ https', () {
      final parts = splitChatLinks('www.google.com');
      expect(parts.single.text, 'www.google.com');
      expect(parts.single.url, 'https://www.google.com');
    });

    test('علامات الترقيم في النهاية ليست من الرابط', () {
      final parts = splitChatLinks('الرابط: http://a.com/x، وشكراً.');
      expect(parts[1].text, 'http://a.com/x');
      expect(parts[2].text, '، وشكراً.');
      final dot = splitChatLinks('http://a.com.');
      expect(dot.first.url, 'http://a.com');
      expect(dot.last.text, '.');
    });

    test('رابطان في سطرين', () {
      final parts = splitChatLinks('https://a.com\nhttps://b.com');
      expect(parts.where((p) => p.url != null).map((p) => p.url).toList(), [
        'https://a.com',
        'https://b.com',
      ]);
    });
  });

  group('reactionSummary', () {
    test('يجمع التفاعلات بترتيب القائمة ويتجاهل غير المعروف', () {
      final summary = reactionSummary({
        'u1': '❤️',
        'u2': '👍',
        'u3': '❤️',
        'u4': 'x',
      });
      expect(summary.map((e) => '${e.emoji}${e.count}').toList(), [
        '👍1',
        '❤️2',
      ]);
    });

    test('بلا تفاعلات قائمة فارغة', () {
      expect(reactionSummary(const {}), isEmpty);
    });
  });

  group('seenCount', () {
    final sentAt = DateTime(2027, 1, 1, 10);
    test('يعدّ من فتح الدردشة بعد الإرسال عدا المرسل', () {
      final count = seenCount(
        senderUid: 'me',
        sentAt: sentAt,
        seenByUid: {
          'me': DateTime(2027, 1, 1, 11),
          'a': DateTime(2027, 1, 1, 10, 5),
          'b': DateTime(2027, 1, 1, 9),
          'c': sentAt,
        },
      );
      expect(count, 2);
    });
  });

  group('typingLabel', () {
    final now = DateTime(2027, 1, 1, 12);
    ChatTyping t(String name, int secondsAgo) => ChatTyping(
      name: name,
      receivedAt: now.subtract(Duration(seconds: secondsAgo)),
    );

    test('لا أحد يكتب', () {
      expect(typingLabel(const {}, myUid: 'me', now: now), isNull);
    });

    test('لا يظهر الكاتب نفسه ولا القديم', () {
      expect(
        typingLabel(
          {'me': t('أنا', 1), 'a': t('أحمد', 20)},
          myUid: 'me',
          now: now,
        ),
        isNull,
      );
    });

    test('شخص واحد', () {
      expect(
        typingLabel({'a': t('أحمد علي', 2)}, myUid: 'me', now: now),
        'أحمد يكتب الآن…',
      );
    });

    test('شخصان', () {
      expect(
        typingLabel(
          {'a': t('أحمد', 2), 'b': t('سارة', 1)},
          myUid: 'me',
          now: now,
        ),
        'أحمد وسارة يكتبان الآن…',
      );
    });

    test('ثلاثة أو أكثر', () {
      expect(
        typingLabel(
          {'a': t('أحمد', 2), 'b': t('سارة', 1), 'c': t('علي', 3)},
          myUid: 'me',
          now: now,
        ),
        '٣ يكتبون الآن…',
      );
    });
  });
}
