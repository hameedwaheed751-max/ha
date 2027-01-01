/// منطق إضافات الدردشة: الروابط، التفاعلات، المشاهدات، ومن يكتب الآن.
library;

/// قطعة من نص الرسالة؛ url غير فارغ إذا كانت رابطاً.
class ChatTextPart {
  const ChatTextPart(this.text, [this.url]);
  final String text;
  final String? url;
}

final RegExp _linkPattern = RegExp(
  r'(https?:\/\/[^\s]+|www\.[^\s]+)',
  caseSensitive: false,
);

/// علامات تُكتب بعد الرابط عادة وليست منه.
const String _trailing = '.,!?;:،؛؟)]}»"\'>';

List<ChatTextPart> splitChatLinks(String text) {
  final parts = <ChatTextPart>[];
  var last = 0;
  for (final match in _linkPattern.allMatches(text)) {
    var link = match.group(0)!;
    while (link.isNotEmpty && _trailing.contains(link[link.length - 1])) {
      link = link.substring(0, link.length - 1);
    }
    if (link.isEmpty || link.toLowerCase() == 'www.') continue;
    if (match.start > last) {
      parts.add(ChatTextPart(text.substring(last, match.start)));
    }
    final url = link.toLowerCase().startsWith('www.') ? 'https://$link' : link;
    parts.add(ChatTextPart(link, url));
    last = match.start + link.length;
  }
  if (last < text.length) parts.add(ChatTextPart(text.substring(last)));
  if (parts.isEmpty) parts.add(ChatTextPart(text));
  return parts;
}

/// التفاعلات المتاحة، وبترتيبها تُعرض تحت الرسالة.
const List<String> chatReactionEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

class ReactionCount {
  const ReactionCount(this.emoji, this.count);
  final String emoji;
  final int count;
}

/// [byUid]: تفاعل كل شخص على رسالة واحدة.
List<ReactionCount> reactionSummary(Map<String, String> byUid) {
  final result = <ReactionCount>[];
  for (final emoji in chatReactionEmojis) {
    final count = byUid.values.where((e) => e == emoji).length;
    if (count > 0) result.add(ReactionCount(emoji, count));
  }
  return result;
}

/// من فتح الدردشة بعد إرسال الرسالة، عدا مرسلها.
int seenCount({
  required String senderUid,
  required DateTime sentAt,
  required Map<String, DateTime> seenByUid,
}) {
  var count = 0;
  seenByUid.forEach((uid, seen) {
    if (uid != senderUid && !seen.isBefore(sentAt)) count++;
  });
  return count;
}

/// حالة كتابة وصلت من جهاز آخر؛ الوقت وقت وصولها لهذا الجهاز كي لا
/// يؤثر فرق الساعات بين الأجهزة.
class ChatTyping {
  const ChatTyping({required this.name, required this.receivedAt});
  final String name;
  final DateTime receivedAt;
}

/// الكاتب يحدّث حالته كل ٣ ثوانٍ، فما لم يتحدث خلال هذه المدة متوقف.
const Duration chatTypingTimeout = Duration(seconds: 8);

String _firstName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'وكيل';
  return trimmed.split(RegExp(r'\s+')).first;
}

const _arabicDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];

String _arabicNumber(int n) =>
    n.toString().split('').map((d) => _arabicDigits[int.parse(d)]).join();

String? typingLabel(
  Map<String, ChatTyping> typing, {
  required String? myUid,
  required DateTime now,
}) {
  final names = <String>[];
  typing.forEach((uid, t) {
    if (uid == myUid) return;
    if (now.difference(t.receivedAt) > chatTypingTimeout) return;
    names.add(_firstName(t.name));
  });
  if (names.isEmpty) return null;
  if (names.length == 1) return '${names[0]} يكتب الآن…';
  if (names.length == 2) return '${names[0]} و${names[1]} يكتبان الآن…';
  return '${_arabicNumber(names.length)} يكتبون الآن…';
}
