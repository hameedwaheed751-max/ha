// ignore_for_file: unnecessary_underscores, use_build_context_synchronously
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import '../models.dart';
import '../theme/app_design.dart';
import '../services/user_role_service.dart';
import '../services/chat_extras.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();
  final Set<String> _knownMessageIds = {};
  final List<ChatMessage> _pendingNotifications = [];
  final FocusNode _inputFocus = FocusNode();
  final Map<String, GlobalKey> _messageKeys = {};
  bool _sending = false;
  Future<bool>? _isAdminFuture;
  Timer? _notificationTimer;
  Timer? _highlightTimer;
  Timer? _typingIdleTimer;
  Timer? _typingRefreshTimer;

  /// الرسالة التي يُكتب الرد عليها الآن.
  ChatReply? _replyTo;
  String? _highlightedId;

  String? get _myUid => FirebaseAuth.instance.currentUser?.uid;

  GlobalKey _keyFor(String id) => _messageKeys.putIfAbsent(id, GlobalKey.new);

  void _startReply(ChatMessage message) {
    if (message.deletedAt != null) return;
    setState(() => _replyTo = ChatReply.of(message));
    _inputFocus.requestFocus();
  }

  void _cancelReply() => setState(() => _replyTo = null);

  /// نص الاقتباس من الرسالة الأصلية كما هي الآن: بعد تعديلها، أو مخفي
  /// إذا حُذفت.
  String _quoteText(ChatReply reply) {
    for (final m in AppStore.chatMessages) {
      if (m.id != reply.messageId) continue;
      if (m.deletedAt != null) return 'تم حذف هذه الرسالة';
      return ChatReply.of(m).preview;
    }
    return reply.preview;
  }

  String _replyAuthor(ChatReply reply) =>
      reply.senderUid.isNotEmpty && reply.senderUid == _myUid
      ? 'أنت'
      : reply.senderName;

  /// ينتقل إلى الرسالة الأصلية؛ القائمة كسولة فيُمرَّر حتى تُبنى.
  Future<void> _jumpToMessage(String id) async {
    final index = AppStore.chatMessages.indexWhere((m) => m.id == id);
    if (index < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الرسالة الأصلية لم تعد موجودة')),
      );
      return;
    }
    for (var step = 0; step < 40; step++) {
      final target = _messageKeys[id]?.currentContext;
      if (target != null) {
        await Scrollable.ensureVisible(
          target,
          alignment: 0.5,
          duration: const Duration(milliseconds: 250),
        );
        break;
      }
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent) break;
      _scrollController.jumpTo(
        (position.pixels + position.viewportDimension * 0.8).clamp(
          0,
          position.maxScrollExtent,
        ),
      );
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    if (!mounted) return;
    setState(() => _highlightedId = id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _highlightedId = null);
    });
  }

  @override
  void initState() {
    super.initState();
    AppStore.markChatOpened();
    _knownMessageIds.addAll(AppStore.chatMessages.map((message) => message.id));
    AppStore.chatMessagesChange.addListener(_handleChatMessagesChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    _isAdminFuture = AppStore.isAdmin;
    _textController.addListener(_onTextChanged);
    // من توقف عن الكتابة تختفي حالته ولو لم يصل حذفها.
    _typingRefreshTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && AppStore.chatTyping.isNotEmpty) setState(() {});
    });
  }

  void _onTextChanged() {
    final typing = _textController.text.trim().isNotEmpty;
    AppStore.noteChatTyping(typing);
    _typingIdleTimer?.cancel();
    if (typing) {
      _typingIdleTimer = Timer(
        const Duration(seconds: 6),
        () => AppStore.noteChatTyping(false),
      );
    }
  }

  @override
  void dispose() {
    _textController.removeListener(_onTextChanged);
    _typingIdleTimer?.cancel();
    _typingRefreshTimer?.cancel();
    AppStore.noteChatTyping(false);
    _textController.dispose();
    _scrollController.dispose();
    _inputFocus.dispose();
    _highlightTimer?.cancel();
    AppStore.chatMessagesChange.removeListener(_handleChatMessagesChanged);
    AppStore.markChatSeen();
    _notificationTimer?.cancel();
    super.dispose();
  }

  void _handleChatMessagesChanged() {
    final newMessages = <ChatMessage>[];
    final currentUid = FirebaseAuth.instance.currentUser?.uid;
    for (final message in AppStore.chatMessages) {
      if (_knownMessageIds.add(message.id) && message.senderUid != currentUid) {
        newMessages.add(message);
      }
    }
    if (newMessages.isEmpty || !mounted) return;
    // الشاشة مفتوحة فالرسالة مقروءة، ولا تُعدّ بعد الخروج.
    AppStore.markChatSeen();

    setState(() {
      _pendingNotifications.addAll(newMessages.reversed);
      _scheduleNextNotification();
    });
  }

  void _scheduleNextNotification() {
    if (_notificationTimer != null || _pendingNotifications.isEmpty) return;
    _notificationTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      setState(() {
        _pendingNotifications.clear();
        _notificationTimer = null;
      });
    });
  }

  void _dismissNotification() {
    if (_pendingNotifications.isEmpty) return;
    _notificationTimer?.cancel();
    setState(() {
      _pendingNotifications.clear();
      _notificationTimer = null;
    });
  }

  Widget _buildIncomingNotification(bool isDark) {
    final count = _pendingNotifications.length;
    final previewMessage = _pendingNotifications.isNotEmpty
        ? _pendingNotifications.last
        : null;
    final senders = _pendingNotifications.map((m) => m.senderName).toSet();
    final senderName = previewMessage?.senderName ?? 'الدردشة';
    final repliedToMe =
        previewMessage?.replyTo != null &&
        previewMessage!.replyTo!.senderUid.isNotEmpty &&
        previewMessage.replyTo!.senderUid == _myUid;
    final previewText = previewMessage == null
        ? ''
        : (repliedToMe ? 'ردّ على رسالتك: ' : '') +
              (previewMessage.text.isEmpty ? 'أرسل صورة' : previewMessage.text);

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF163B2D) : const Color(0xFFE7F6EC),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isDark ? const Color(0xFF2E6B4B) : const Color(0xFFB9E4C7),
        ),
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12),
            child: CircleAvatar(
              radius: 14,
              backgroundColor: const Color(0xFF22834D),
              child: Text(
                count.toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    count > 1 ? 'رسائل جديدة' : 'رسالة جديدة',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isDark ? Colors.white : const Color(0xFF17452B),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    count == 1
                        ? '$senderName: $previewText'
                        : senders.length == 1
                        ? '$count رسائل واردة من $senderName'
                        : '$count رسائل من ${senders.length} أشخاص، آخرها من $senderName',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isDark
                          ? const Color(0xFFD1E8D8)
                          : const Color(0xFF315B40),
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: 'إغلاق الإشعار',
            onPressed: _dismissNotification,
            icon: Icon(
              Icons.close_rounded,
              size: 19,
              color: isDark ? Colors.white70 : const Color(0xFF315B40),
            ),
          ),
        ],
      ),
    );
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      // القائمة معكوسة: الأحدث عند الإزاحة صفر، أسفل الشاشة.
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _sendText() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final ok = await AppStore.sendChatMessage(text, replyTo: _replyTo);
    if (!mounted) return;
    if (ok) {
      _textController.clear();
      AppStore.noteChatTyping(false);
      _replyTo = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('فشل إرسال الرسالة')));
    }
    setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        backgroundColor: isDark
            ? AppColors.darkCanvas
            : const Color(0xfff5f7fb),
        appBar: AppBar(
          backgroundColor: isDark ? AppColors.darkSurface : Colors.white,
          automaticallyImplyLeading: false,
          leading: IconButton(
            tooltip: 'رجوع',
            onPressed: () => Navigator.maybePop(context),
            icon: Icon(
              Icons.arrow_forward_rounded,
              color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1F2937),
            ),
          ),
          title: Text(
            'الدردشة',
            style: TextStyle(
              color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1F2937),
            ),
          ),
          centerTitle: true,
          actions: [
            FutureBuilder<bool>(
              future: _isAdminFuture,
              builder: (context, snapshot) {
                final isAdmin = snapshot.data == true;
                if (!isAdmin) return const SizedBox.shrink();
                return IconButton(
                  tooltip: 'حذف جميع الرسائل',
                  onPressed: () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('حذف جميع الرسائل'),
                        content: const Text(
                          'هل أنت متأكد من حذف جميع الرسائل؟ لا يمكن التراجع عن هذا الإجراء.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('إلغاء'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('حذف الكل'),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true) {
                      await AppStore.deleteAllChat();
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('تم حذف جميع الرسائل')),
                      );
                    }
                  },
                  icon: Icon(Icons.delete_forever_rounded, color: Colors.red),
                );
              },
            ),
          ],
        ),
        body: Column(
          children: [
            if (_pendingNotifications.isNotEmpty)
              _buildIncomingNotification(isDark),
            Expanded(
              child: AnimatedBuilder(
                animation: Listenable.merge([
                  AppStore.chatMessagesChange,
                  AppStore.chatExtrasChange,
                ]),
                builder: (context, _) {
                  final messages = AppStore.chatMessages;
                  if (messages.isEmpty) {
                    return Center(
                      child: Text(
                        'لا توجد رسائل بعد',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF94A3B8)
                              : Colors.grey.shade600,
                        ),
                      ),
                    );
                  }
                  return ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: messages.length,
                    reverse: true,
                    itemBuilder: (context, index) {
                      final msg = messages[index];
                      final isMe =
                          msg.senderUid ==
                          FirebaseAuth.instance.currentUser?.uid;
                      final time =
                          '${msg.sentAt.hour.toString().padLeft(2, '0')}:${msg.sentAt.minute.toString().padLeft(2, '0')}';
                      final isDeleted = msg.deletedAt != null;
                      final highlighted = _highlightedId == msg.id;
                      final reactions = isDeleted
                          ? const <ReactionCount>[]
                          : reactionSummary(
                              AppStore.chatReactions[msg.id] ?? const {},
                            );
                      final myReaction = AppStore.myChatReaction(msg.id);
                      final seen = isMe && !isDeleted
                          ? seenCount(
                              senderUid: msg.senderUid,
                              sentAt: msg.sentAt,
                              seenByUid: AppStore.chatSeenByUid,
                            )
                          : 0;
                      final metaColor = isMe
                          ? Colors.white70
                          : (isDark
                                ? const Color(0xFF94A3B8)
                                : Colors.grey.shade600);
                      // القائمة معكوسة: الأقدم بعد هذه الرسالة في الفهرس.
                      final older = index + 1 < messages.length
                          ? messages[index + 1]
                          : null;
                      final newDay =
                          older == null || !_sameDay(older.sentAt, msg.sentAt);
                      final bubble = SwipeToReply(
                        key: _keyFor(msg.id),
                        enabled: !isDeleted,
                        onReply: () => _startReply(msg),
                        child: GestureDetector(
                          onLongPress: () => _showMessageOptions(context, msg),
                          child: Align(
                            alignment: isMe
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                              margin: const EdgeInsets.symmetric(vertical: 6),
                              padding: const EdgeInsets.all(12),
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.of(context).size.width * 0.75,
                              ),
                              decoration: BoxDecoration(
                                color: isMe
                                    ? (isDark
                                          ? const Color(0xFF2563EB)
                                          : Colors.blue.shade600)
                                    : (isDark
                                          ? AppColors.darkSurface
                                          : Colors.white),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: highlighted
                                      ? Colors.amber
                                      : (isDark
                                            ? AppColors.darkLine
                                            : Colors.grey.shade200),
                                  width: highlighted ? 2 : 1,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          msg.senderName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: isMe
                                                ? Colors.white
                                                : const Color(0xFF7C3AED),
                                            fontWeight: FontWeight.w900,
                                            fontSize: 13,
                                            letterSpacing: 0.2,
                                          ),
                                        ),
                                      ),
                                      // الشارة من حساب المرسل الفعلي، لا من
                                      // الاسم الذي يكتبه.
                                      if (msg.senderUid ==
                                          UserRoleService.trustedAdminUid) ...[
                                        const SizedBox(width: 6),
                                        const AdminBadge(),
                                      ],
                                    ],
                                  ),
                                  if (!isDeleted && msg.replyTo != null) ...[
                                    const SizedBox(height: 6),
                                    ReplyQuote(
                                      author: _replyAuthor(msg.replyTo!),
                                      text: _quoteText(msg.replyTo!),
                                      onMine: isMe,
                                      isDark: isDark,
                                      onTap: () => _jumpToMessage(
                                        msg.replyTo!.messageId,
                                      ),
                                    ),
                                  ],
                                  if (isDeleted) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      'تم حذف هذه الرسالة',
                                      style: TextStyle(
                                        color: isMe
                                            ? Colors.white70
                                            : (isDark
                                                  ? const Color(0xFF94A3B8)
                                                  : Colors.grey.shade600),
                                        fontSize: 14,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  ] else if (msg.text.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    ChatLinkText(
                                      text: msg.text,
                                      style: TextStyle(
                                        color: isMe
                                            ? Colors.white
                                            : (isDark
                                                  ? const Color(0xFFE2E8F0)
                                                  : const Color(0xFF1F2937)),
                                        fontSize: 15,
                                      ),
                                      linkColor: isMe
                                          ? Colors.white
                                          : (isDark
                                                ? const Color(0xFF93C5FD)
                                                : Colors.blue.shade700),
                                    ),
                                  ],
                                  if (!isDeleted &&
                                      msg.imageUrl != null &&
                                      msg.imageUrl!.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    GestureDetector(
                                      onTap: () =>
                                          openChatImage(context, msg.imageUrl!),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: Image.network(
                                          msg.imageUrl!,
                                          width:
                                              MediaQuery.of(
                                                context,
                                              ).size.width *
                                              0.5,
                                          fit: BoxFit.cover,
                                          loadingBuilder:
                                              (context, child, progress) {
                                                if (progress == null) {
                                                  return child;
                                                }
                                                return const SizedBox(
                                                  height: 120,
                                                  child: Center(
                                                    child:
                                                        CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                        ),
                                                  ),
                                                );
                                              },
                                          errorBuilder:
                                              (context, error, stackTrace) =>
                                                  const Icon(
                                                    Icons.broken_image_rounded,
                                                    size: 48,
                                                  ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (reactions.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    ChatReactionsBar(
                                      reactions: reactions,
                                      mine: myReaction,
                                      onMine: isMe,
                                      isDark: isDark,
                                      onTap: (emoji) => _react(msg, emoji),
                                    ),
                                  ],
                                  const SizedBox(height: 4),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        !isDeleted && msg.editedAt != null
                                            ? 'معدّلة · $time'
                                            : time,
                                        style: TextStyle(
                                          color: metaColor,
                                          fontSize: 11,
                                        ),
                                      ),
                                      if (isMe && !isDeleted) ...[
                                        const SizedBox(width: 6),
                                        Icon(
                                          seen > 0
                                              ? Icons.done_all_rounded
                                              : Icons.done_rounded,
                                          size: 14,
                                          color: metaColor,
                                        ),
                                        if (seen > 0) ...[
                                          const SizedBox(width: 3),
                                          Text(
                                            'شاهدها $seen',
                                            key: ValueKey('seen-${msg.id}'),
                                            style: TextStyle(
                                              color: metaColor,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                      if (!newDay) return bubble;
                      return Column(
                        children: [
                          ChatDaySeparator(label: chatDayLabel(msg.sentAt)),
                          bubble,
                        ],
                      );
                    },
                  );
                },
              ),
            ),
            AnimatedBuilder(
              animation: AppStore.chatExtrasChange,
              builder: (context, _) {
                final label = typingLabel(
                  AppStore.chatTyping,
                  myUid: _myUid,
                  now: DateTime.now(),
                );
                if (label == null) return const SizedBox.shrink();
                return Container(
                  key: const ValueKey('typing-indicator'),
                  width: double.infinity,
                  color: isDark ? AppColors.darkSurface : Colors.white,
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: isDark
                          ? const Color(0xFFA5B4FC)
                          : Colors.blue.shade700,
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                );
              },
            ),
            if (_replyTo != null)
              Container(
                key: const ValueKey('reply-bar'),
                color: isDark ? AppColors.darkSurface : Colors.white,
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
                child: Row(
                  children: [
                    Icon(
                      Icons.reply_rounded,
                      size: 20,
                      color: isDark
                          ? const Color(0xFFA5B4FC)
                          : Colors.blue.shade700,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ReplyQuote(
                        author: 'الرد على ${_replyAuthor(_replyTo!)}',
                        text: _replyTo!.preview,
                        onMine: false,
                        isDark: isDark,
                      ),
                    ),
                    IconButton(
                      tooltip: 'إلغاء الرد',
                      onPressed: _cancelReply,
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
            ChatComposer(
              controller: _textController,
              focusNode: _inputFocus,
              sending: _sending,
              isDark: isDark,
              showTopBorder: _replyTo == null,
              onSend: _sendText,
              onPickImage: _pickAndSendImage,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAndSendImage() async {
    final xfile = await _imagePicker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 80,
      // تصغير قبل الرفع: أسرع، وتحت حد السيرفر 4 ميغا.
      maxWidth: 1600,
      maxHeight: 1600,
    );
    if (xfile == null) return;
    await _sendImage(xfile);
  }

  Future<void> _sendImage(XFile file) async {
    setState(() => _sending = true);
    try {
      final upload = await AppStore.uploadChatImage(file);
      if (!mounted) return;
      if (upload.url == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(upload.error ?? 'تعذر رفع الصورة')),
        );
        return;
      }
      final ok = await AppStore.sendChatMessage(
        '',
        imageUrl: upload.url,
        replyTo: _replyTo,
      );
      if (!mounted) return;
      if (ok) {
        _replyTo = null;
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('فشل إرسال الصورة')));
      }
    } catch (e) {
      if (mounted) {
        debugPrint('send chat image error: $e');
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر إرسال الصورة، حاول مجدداً')),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _showMessageOptions(
    BuildContext context,
    ChatMessage msg,
  ) async {
    final isMe = msg.senderUid == FirebaseAuth.instance.currentUser?.uid;
    final isAdminUser = await (_isAdminFuture ?? AppStore.isAdmin);
    if (!mounted) return;
    final isDeleted = msg.deletedAt != null;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isDeleted)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final emoji in chatReactionEmojis)
                      InkWell(
                        key: ValueKey('react-$emoji'),
                        borderRadius: BorderRadius.circular(24),
                        onTap: () {
                          Navigator.pop(ctx);
                          _react(msg, emoji);
                        },
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppStore.myChatReaction(msg.id) == emoji
                                ? Colors.blue.withValues(alpha: 0.18)
                                : null,
                          ),
                          child: Text(
                            emoji,
                            style: const TextStyle(fontSize: 26),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (!isDeleted)
              ListTile(
                leading: const Icon(Icons.reply_rounded),
                title: const Text('رد'),
                onTap: () {
                  Navigator.pop(ctx);
                  _startReply(msg);
                },
              ),
            if (!isDeleted && msg.text.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('نسخ'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await Clipboard.setData(ClipboardData(text: msg.text));
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('تم نسخ الرسالة')),
                  );
                },
              ),
            if (!isDeleted && (isMe || isAdminUser)) ...[
              ListTile(
                leading: const Icon(Icons.delete_rounded),
                title: const Text('حذف'),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteMessage(context, msg);
                },
              ),
            ],
            if (!isDeleted && isMe && msg.text.isNotEmpty) ...[
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('تعديل'),
                onTap: () {
                  Navigator.pop(ctx);
                  _editMessage(context, msg);
                },
              ),
            ],
            ListTile(
              leading: const Icon(Icons.close_rounded),
              title: const Text('إلغاء'),
              onTap: () => Navigator.pop(ctx),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _react(ChatMessage msg, String emoji) async {
    final ok = await AppStore.toggleChatReaction(msg.id, emoji);
    if (ok || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تعذر حفظ التفاعل')));
  }

  Future<void> _editMessage(BuildContext context, ChatMessage msg) async {
    final controller = TextEditingController(text: msg.text);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعديل الرسالة'),
        content: TextField(
          controller: controller,
          maxLines: null,
          maxLength: AppStore.chatTextMaxLength,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (ok == true && controller.text.trim().isNotEmpty) {
      final result = await AppStore.editChatMessage(
        msg.id,
        controller.text.trim(),
      );
      if (!mounted) return;
      if (result) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تم تعديل الرسالة')));
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تعذر تعديل الرسالة')));
      }
    }
  }

  Future<void> _deleteMessage(BuildContext context, ChatMessage msg) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف الرسالة'),
        content: const Text('هل أنت متأكد من حذف هذه الرسالة؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      final result = await AppStore.deleteChatMessage(msg.id);
      if (!mounted) return;
      if (result) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تم حذف الرسالة')));
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تعذر حذف الرسالة')));
      }
    }
  }
}

/// سحب الرسالة أفقياً يبدأ الرد عليها، كتطبيقات المحادثة.
/// نص الرسالة مع روابط تُفتح بالضغط.
class ChatLinkText extends StatefulWidget {
  const ChatLinkText({
    super.key,
    required this.text,
    required this.style,
    required this.linkColor,
    this.opener,
  });

  final String text;
  final TextStyle style;
  final Color linkColor;

  /// قابل للاستبدال في الاختبارات.
  final Future<bool> Function(Uri uri)? opener;

  @override
  State<ChatLinkText> createState() => _ChatLinkTextState();
}

class _ChatLinkTextState extends State<ChatLinkText> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    var ok = false;
    if (uri != null) {
      try {
        ok =
            await (widget.opener ??
                (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
      } catch (_) {
        ok = false;
      }
    }
    if (ok || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تعذّر فتح الرابط')));
  }

  @override
  Widget build(BuildContext context) {
    final parts = splitChatLinks(widget.text);
    if (parts.every((p) => p.url == null)) {
      return Text(widget.text, style: widget.style);
    }
    _disposeRecognizers();
    final linkStyle = widget.style.copyWith(
      color: widget.linkColor,
      decoration: TextDecoration.underline,
      decorationColor: widget.linkColor,
      fontWeight: FontWeight.w600,
    );
    return Text.rich(
      TextSpan(
        style: widget.style,
        children: [
          for (final part in parts)
            if (part.url == null)
              TextSpan(text: part.text)
            else
              TextSpan(
                text: part.text,
                style: linkStyle,
                recognizer:
                    (TapGestureRecognizer()..onTap = () => _open(part.url!))
                        .also(_recognizers.add),
              ),
        ],
      ),
    );
  }
}

extension _Also<T> on T {
  T also(void Function(T) f) {
    f(this);
    return this;
  }
}

/// التفاعلات تحت الرسالة؛ الضغط على إيموجي يضيف تفاعلك أو يلغيه.
class ChatReactionsBar extends StatelessWidget {
  const ChatReactionsBar({
    super.key,
    required this.reactions,
    required this.mine,
    required this.onMine,
    required this.isDark,
    required this.onTap,
  });

  final List<ReactionCount> reactions;
  final String? mine;
  final bool onMine;
  final bool isDark;
  final void Function(String emoji) onTap;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final r in reactions)
          InkWell(
            key: ValueKey('reaction-chip-${r.emoji}'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => onTap(r.emoji),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: onMine
                    ? Colors.white.withValues(
                        alpha: r.emoji == mine ? 0.32 : 0.16,
                      )
                    : (r.emoji == mine
                          ? Colors.blue.withValues(alpha: 0.16)
                          : (isDark
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.grey.shade100)),
                borderRadius: BorderRadius.circular(12),
                border: r.emoji == mine
                    ? Border.all(
                        color: onMine ? Colors.white70 : Colors.blue.shade300,
                      )
                    : null,
              ),
              child: Text(
                '${r.emoji} ${r.count}',
                style: TextStyle(
                  fontSize: 13,
                  color: onMine
                      ? Colors.white
                      : (isDark
                            ? const Color(0xFFE2E8F0)
                            : const Color(0xFF1F2937)),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class SwipeToReply extends StatefulWidget {
  const SwipeToReply({
    super.key,
    required this.child,
    required this.onReply,
    this.enabled = true,
  });

  static const double trigger = 56;
  static const double maxOffset = 80;

  final Widget child;
  final VoidCallback onReply;
  final bool enabled;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> {
  double _offset = 0;
  bool _armed = false;

  void _update(DragUpdateDetails details) {
    final next = (_offset + details.delta.dx).clamp(
      -SwipeToReply.maxOffset,
      SwipeToReply.maxOffset,
    );
    final armed = next.abs() >= SwipeToReply.trigger;
    if (armed && !_armed) HapticFeedback.selectionClick();
    setState(() {
      _offset = next;
      _armed = armed;
    });
  }

  void _end([DragEndDetails? _]) {
    if (_armed) widget.onReply();
    setState(() {
      _offset = 0;
      _armed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final progress = (_offset.abs() / SwipeToReply.trigger).clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: Stack(
        alignment: _offset >= 0
            ? AlignmentDirectional.centerStart
            : AlignmentDirectional.centerEnd,
        children: [
          if (_offset != 0)
            Opacity(
              opacity: progress,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: CircleAvatar(
                  radius: 15,
                  backgroundColor: Colors.blue.withValues(alpha: 0.15),
                  child: Icon(
                    Icons.reply_rounded,
                    size: 18,
                    color: Colors.blue.shade700,
                  ),
                ),
              ),
            ),
          AnimatedContainer(
            duration: Duration(milliseconds: _offset == 0 ? 180 : 0),
            transform: Matrix4.translationValues(_offset, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

/// اقتباس الرسالة الأصلية داخل الرد وفوق خانة الكتابة.
class ReplyQuote extends StatelessWidget {
  const ReplyQuote({
    super.key,
    required this.author,
    required this.text,
    required this.onMine,
    required this.isDark,
    this.onTap,
  });

  final String author;
  final String text;
  final bool onMine;
  final bool isDark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = onMine ? Colors.white : const Color(0xFF7C3AED);
    final background = onMine
        ? Colors.white.withValues(alpha: 0.18)
        : (isDark ? AppColors.darkCanvas : const Color(0xFFF1F5F9));
    final textColor = onMine
        ? Colors.white70
        : (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(8),
          border: BorderDirectional(start: BorderSide(color: accent, width: 3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: accent,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
            Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: textColor, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// عنوان اليوم فوق أول رسالة منه: اليوم، أمس، أو التاريخ.
String chatDayLabel(DateTime day, {DateTime? now}) {
  final today = now ?? DateTime.now();
  if (_sameDay(day, today)) return 'اليوم';
  if (_sameDay(day, today.subtract(const Duration(days: 1)))) return 'أمس';
  return '${day.day}/${day.month}/${day.year}';
}

class ChatDaySeparator extends StatelessWidget {
  const ChatDaySeparator({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: isDark ? AppColors.darkSurface : const Color(0xFFE2E8F0),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569),
            ),
          ),
        ),
      ),
    );
  }
}

/// شارة رسائل الإدارة.
class AdminBadge extends StatelessWidget {
  const AdminBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B),
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.verified_rounded, size: 12, color: Colors.white),
          SizedBox(width: 3),
          Text(
            'الإدارة',
            style: TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

/// خانة الكتابة وزرّا الصورة والإرسال. تبقى فوق أزرار النظام في الشاشات
/// الممتدة إلى الحافة، وتتمدد حتى خمسة أسطر.
class ChatComposer extends StatelessWidget {
  const ChatComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.isDark,
    required this.showTopBorder,
    required this.onSend,
    required this.onPickImage,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final bool isDark;
  final bool showTopBorder;
  final VoidCallback onSend;
  final VoidCallback onPickImage;

  @override
  Widget build(BuildContext context) {
    final iconColor = isDark ? const Color(0xFFA5B4FC) : Colors.blue.shade700;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : Colors.white,
        border: showTopBorder
            ? Border(
                top: BorderSide(
                  color: isDark ? AppColors.darkLine : Colors.grey.shade200,
                ),
              )
            : null,
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 4),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 4, 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  minLines: 1,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                  textCapitalization: TextCapitalization.sentences,
                  maxLength: AppStore.chatTextMaxLength,
                  maxLengthEnforcement: MaxLengthEnforcement.enforced,
                  style: TextStyle(
                    color: isDark
                        ? const Color(0xFFE2E8F0)
                        : const Color(0xFF1F2937),
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: 'اكتب رسالة...',
                    hintStyle: TextStyle(
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : Colors.grey.shade600,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(
                        color: isDark
                            ? AppColors.darkLine
                            : Colors.grey.shade300,
                      ),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'إرسال صورة',
                onPressed: sending ? null : onPickImage,
                icon: Icon(Icons.image_rounded, color: iconColor),
              ),
              IconButton(
                tooltip: 'إرسال',
                onPressed: sending ? null : onSend,
                icon: sending
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(Icons.send_rounded, color: iconColor),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// يفتح صورة الدردشة بحجم الشاشة مع التكبير بالإصبعين.
Future<void> openChatImage(BuildContext context, String url) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('الصورة'),
        ),
        // منطقة العرض تملأ الشاشة والصورة تُمدّ إليها بنسبتها، فيكون
        // التكبير بالإصبعين على الشاشة كلها لا داخل إطار صغير.
        body: SizedBox.expand(
          child: InteractiveViewer(
            maxScale: 5,
            child: Image.network(
              url,
              width: double.infinity,
              height: double.infinity,
              fit: BoxFit.contain,
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : const Center(
                      child: CircularProgressIndicator(color: Colors.white70),
                    ),
              errorBuilder: (context, error, stackTrace) => const Center(
                child: Icon(
                  Icons.broken_image_rounded,
                  color: Colors.white54,
                  size: 64,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
