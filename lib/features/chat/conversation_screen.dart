import 'dart:async';

import 'package:flutter/material.dart';

import '../../addons/addon_registry.dart';
import '../../config/app_config.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/chat/chat_repository.dart';
import '../../core/models/chat_message.dart';
import '../settings/device_management_screen.dart';
import '../settings/safety_verification_screen.dart';

/// Main two-person E2EE conversation screen (Phase 4: replies, reactions,
/// edit/delete, presence, last-seen, typing & recording indicators).
class ConversationScreen extends StatefulWidget {
  const ConversationScreen({
    super.key,
    required this.auth,
    this.repositoryOverride,
  });

  final AuthController auth;
  final ChatRepository? repositoryOverride;

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> with WidgetsBindingObserver {
  static const List<String> _quickEmojis = ['❤️', '😂', '😮', '😢', '👍', '🔥'];

  late final ChatRepository _repo;
  late final bool _ownsRepo;
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();

  ChatMessage? _replyTarget;
  ChatMessage? _editingTarget;
  String? _highlightedServerId;
  Timer? _highlightTimer;
  Timer? _typingIdleTimer;
  int _lastMessageCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsRepo = widget.repositoryOverride == null;
    _repo = widget.repositoryOverride ?? ChatRepository(auth: widget.auth);
    _repo.addListener(_onRepoChanged);
    _repo.start().then((_) => _repo.setConversationVisible(true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _repo.setConversationVisible(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      _repo.refresh();
    }
  }

  void _onRepoChanged() {
    if (!mounted) return;
    final countIncreased = _repo.messages.length > _lastMessageCount;
    _lastMessageCount = _repo.messages.length;
    setState(() {});
    if (countIncreased) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _highlightTimer?.cancel();
    _typingIdleTimer?.cancel();
    _repo.setConversationVisible(false);
    _repo.removeListener(_onRepoChanged);
    if (_ownsRepo) _repo.dispose();
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onComposerChanged(String value) {
    _typingIdleTimer?.cancel();
    if (value.trim().isEmpty) {
      _repo.broadcastActivity('idle');
      return;
    }
    _repo.broadcastActivity('typing');
    _typingIdleTimer = Timer(const Duration(seconds: 3), () {
      _repo.broadcastActivity('idle');
    });
  }

  Future<void> _submitComposer() async {
    final text = _composer.text;
    if (text.trim().isEmpty) return;

    _typingIdleTimer?.cancel();
    _repo.broadcastActivity('idle');

    final editing = _editingTarget;
    final replyTo = _replyTarget?.id;

    _composer.clear();
    setState(() {
      _editingTarget = null;
      _replyTarget = null;
    });

    if (editing != null) {
      try {
        await _repo.editMessage(editing, text);
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not edit message right now.')),
        );
      }
      return;
    }

    await _repo.sendTextMessage(text, replyTo: replyTo);
  }

  void _startReply(ChatMessage message) {
    if (message.id == null) return;
    setState(() {
      _editingTarget = null;
      _replyTarget = message;
    });
  }

  void _startEdit(ChatMessage message) {
    setState(() {
      _replyTarget = null;
      _editingTarget = message;
      _composer.text = message.text;
      _composer.selection = TextSelection.fromPosition(
        TextPosition(offset: _composer.text.length),
      );
    });
  }

  Future<void> _confirmDelete(ChatMessage message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete message?'),
        content: const Text(
          'This replaces the encrypted message content with a deleted notice for both participants.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _repo.deleteMessage(message);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete message right now.')),
      );
    }
  }

  void _jumpToMessage(String serverMessageId) {
    final index = _repo.messages.indexWhere((m) => m.id == serverMessageId);
    if (index == -1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Original message is not loaded locally.')),
      );
      return;
    }
    if (_scroll.hasClients && _repo.messages.isNotEmpty) {
      final ratio = index / _repo.messages.length;
      final target = (_scroll.position.maxScrollExtent * ratio)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    }
    _highlightTimer?.cancel();
    setState(() => _highlightedServerId = serverMessageId);
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightedServerId = null);
    });
  }

  Future<void> _showMessageActions(ChatMessage message, bool isMine) async {
    final serverId = message.id;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (serverId != null && !message.isDeleted)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: _quickEmojis
                        .map(
                          (emoji) => InkWell(
                            borderRadius: BorderRadius.circular(24),
                            onTap: () {
                              Navigator.of(ctx).pop();
                              _repo.toggleReaction(serverId, emoji);
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Text(emoji, style: const TextStyle(fontSize: 24)),
                            ),
                          ),
                        )
                        .toList(growable: false),
                  ),
                ),
              if (serverId != null && !message.isDeleted) const Divider(height: 12),
              if (serverId != null)
                ListTile(
                  leading: const Icon(Icons.reply_rounded),
                  title: const Text('Reply'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _startReply(message);
                  },
                ),
              if (isMine &&
                  serverId != null &&
                  !message.isDeleted &&
                  message.type == MessageType.text)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _startEdit(message);
                  },
                ),
              if (isMine && serverId != null && !message.isDeleted)
                ListTile(
                  leading: Icon(Icons.delete_outline, color: Theme.of(ctx).colorScheme.error),
                  title: Text(
                    'Delete',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _confirmDelete(message);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _subtitleText() {
    if (!_repo.isConnected) return 'Offline • local cache';
    if (_repo.peer == null) return 'Waiting for partner';
    switch (_repo.peerActivity) {
      case PeerActivity.typing:
        return 'Typing...';
      case PeerActivity.recordingVoice:
        return 'Recording voice note...';
      case PeerActivity.online:
        return 'Online';
      case PeerActivity.offline:
        final seen = _repo.peer?.lastSeenAt?.toLocal();
        if (seen == null) return 'Encrypted • connected';
        final hh = seen.hour.toString().padLeft(2, '0');
        final mm = seen.minute.toString().padLeft(2, '0');
        return 'Last seen $hh:$mm';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final myDeviceId = widget.auth.session?.deviceId ?? '';
    final headerActions = AddonRegistry.instance.headerActions;
    final headerExtras = AddonRegistry.instance.chatHeaderExtrasBuilders;
    final composerActions = AddonRegistry.instance.composerActions;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _repo.peer?.deviceLabel ?? AppConfig.appName,
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            Text(
              _subtitleText(),
              style: text.labelSmall?.copyWith(
                color: _repo.peerActivity == PeerActivity.typing ||
                        _repo.peerActivity == PeerActivity.recordingVoice
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          ...headerActions.map(
            (action) => IconButton(
              tooltip: action.label,
              icon: Icon(action.icon),
              onPressed: () => action.onTap(context),
            ),
          ),
          IconButton(
            tooltip: 'Encryption safety code',
            icon: const Icon(Icons.verified_user_outlined),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SafetyVerificationScreen(
                    localE2eePubB64: _repo.localE2eePubB64,
                    peer: _repo.peer,
                    deviceSecurityLevel: widget.auth.deviceSecurityLevel,
                  ),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Device & recovery',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DeviceManagementScreen(auth: widget.auth),
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_repo.lastError != null)
              Material(
                color: scheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _repo.lastError!,
                          style: text.bodySmall?.copyWith(color: scheme.onErrorContainer),
                        ),
                      ),
                      TextButton(
                        onPressed: _repo.refresh,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
            ...headerExtras.map((b) => b(context)),
            Expanded(
              child: _repo.isLoading && _repo.messages.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : _repo.messages.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              'Your private space is ready.\nSend your first encrypted message.',
                              textAlign: TextAlign.center,
                              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          itemCount: _repo.messages.length,
                          itemBuilder: (context, index) {
                            final msg = _repo.messages[index];
                            final isMine = msg.senderDeviceId == myDeviceId;
                            final replyOriginal = _repo.findByServerId(msg.replyTo);
                            final reactions = _repo.reactionsFor(msg.id);
                            final isHighlighted =
                                msg.id != null && msg.id == _highlightedServerId;

                            final bubble = _MessageBubble(
                              message: msg,
                              isMine: isMine,
                              replyOriginal: replyOriginal,
                              reactions: reactions,
                              myDeviceId: myDeviceId,
                              highlighted: isHighlighted,
                              onLongPress: () => _showMessageActions(msg, isMine),
                              onReplyPreviewTap: msg.replyTo != null
                                  ? () => _jumpToMessage(msg.replyTo!)
                                  : null,
                              onReactionTap: msg.id != null
                                  ? (emoji) => _repo.toggleReaction(msg.id!, emoji)
                                  : null,
                              onRetry: msg.deliveryStatus == DeliveryStatus.failed
                                  ? () => _repo.retryFailedMessage(msg.clientMsgId)
                                  : null,
                            );

                            if (msg.id == null) return bubble;

                            return Dismissible(
                              key: ValueKey('swipe-${msg.clientMsgId}'),
                              direction: DismissDirection.startToEnd,
                              confirmDismiss: (_) async {
                                _startReply(msg);
                                return false;
                              },
                              background: Container(
                                alignment: Alignment.centerLeft,
                                padding: const EdgeInsets.only(left: 16),
                                child: Icon(Icons.reply_rounded, color: scheme.primary),
                              ),
                              child: bubble,
                            );
                          },
                        ),
            ),
            const Divider(height: 1),
            if (_replyTarget != null || _editingTarget != null)
              Container(
                color: scheme.surfaceContainerHighest,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      _editingTarget != null ? Icons.edit_outlined : Icons.reply_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _editingTarget != null
                            ? 'Editing: ${_editingTarget!.text}'
                            : 'Replying to: ${_replyTarget!.replyPreviewText}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() {
                        final wasEditing = _editingTarget != null;
                        _replyTarget = null;
                        _editingTarget = null;
                        if (wasEditing) _composer.clear();
                      }),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
              child: Row(
                children: [
                  if (composerActions.isNotEmpty)
                    IconButton(
                      tooltip: 'Add-ons',
                      icon: const Icon(Icons.auto_awesome_outlined),
                      onPressed: () => _showComposerAddons(context, composerActions),
                    ),
                  Expanded(
                    child: TextField(
                      controller: _composer,
                      minLines: 1,
                      maxLines: 4,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: _onComposerChanged,
                      onSubmitted: (_) => _submitComposer(),
                      decoration: InputDecoration(
                        hintText: _editingTarget != null ? 'Edit message' : 'Message',
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    tooltip: _editingTarget != null ? 'Save edit' : 'Send',
                    icon: Icon(_editingTarget != null ? Icons.check_rounded : Icons.send_rounded),
                    onPressed: _submitComposer,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showComposerAddons(BuildContext context, List<CupidAddonAction> actions) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: actions
              .map(
                (action) => ListTile(
                  leading: Icon(action.icon),
                  title: Text(action.label),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    action.onTap(context);
                  },
                ),
              )
              .toList(growable: false),
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.isMine,
    required this.reactions,
    required this.myDeviceId,
    required this.highlighted,
    this.replyOriginal,
    this.onLongPress,
    this.onReplyPreviewTap,
    this.onReactionTap,
    this.onRetry,
  });

  final ChatMessage message;
  final bool isMine;
  final ChatMessage? replyOriginal;
  final List<MessageReaction> reactions;
  final String myDeviceId;
  final bool highlighted;
  final VoidCallback? onLongPress;
  final VoidCallback? onReplyPreviewTap;
  final void Function(String emoji)? onReactionTap;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final bubbleColor = highlighted
        ? scheme.tertiaryContainer
        : (isMine ? scheme.primaryContainer : scheme.surfaceContainerHighest);
    final fgColor = highlighted
        ? scheme.onTertiaryContainer
        : (isMine ? scheme.onPrimaryContainer : scheme.onSurface);
    final localTime = message.createdAt.toLocal();
    final timeStr =
        '${localTime.hour.toString().padLeft(2, '0')}:${localTime.minute.toString().padLeft(2, '0')}';

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        child: Column(
          crossAxisAlignment: isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: onRetry,
              onLongPress: onLongPress,
              borderRadius: BorderRadius.circular(16),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                margin: const EdgeInsets.symmetric(vertical: 3),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: message.deliveryStatus == DeliveryStatus.failed
                      ? scheme.errorContainer
                      : bubbleColor,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message.replyTo != null)
                      GestureDetector(
                        onTap: onReplyPreviewTap,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: fgColor.withValues(alpha: 0.08),
                            border: Border(
                              left: BorderSide(color: scheme.primary, width: 3),
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            replyOriginal?.replyPreviewText ?? 'Original message unavailable',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.labelSmall?.copyWith(
                              color: fgColor.withValues(alpha: 0.8),
                              fontStyle: (replyOriginal == null ||
                                      replyOriginal!.isDeleted ||
                                      replyOriginal!.isMediaExpired)
                                  ? FontStyle.italic
                                  : FontStyle.normal,
                            ),
                          ),
                        ),
                      ),
                    Text(
                      message.text,
                      style: text.bodyMedium?.copyWith(
                        color: message.deliveryStatus == DeliveryStatus.failed
                            ? scheme.onErrorContainer
                            : fgColor,
                        fontStyle: (message.isDeleted ||
                                message.isMediaExpired ||
                                message.decryptionFailed)
                            ? FontStyle.italic
                            : FontStyle.normal,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (message.isEdited)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Text(
                              'edited',
                              style: text.labelSmall?.copyWith(
                                color: fgColor.withValues(alpha: 0.7),
                              ),
                            ),
                          ),
                        Text(
                          timeStr,
                          style: text.labelSmall?.copyWith(
                            color: fgColor.withValues(alpha: 0.7),
                          ),
                        ),
                        if (isMine) ...[
                          const SizedBox(width: 4),
                          _StatusIcon(status: message.deliveryStatus),
                        ],
                      ],
                    ),
                    if (message.errorText != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          message.errorText!,
                          style: text.labelSmall?.copyWith(color: scheme.error),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (reactions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Wrap(
                  spacing: 4,
                  children: reactions
                      .map(
                        (r) => ActionChip(
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          backgroundColor: r.deviceId == myDeviceId
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHighest,
                          label: Text(r.emoji, style: const TextStyle(fontSize: 13)),
                          onPressed: () => onReactionTap?.call(r.emoji),
                        ),
                      )
                      .toList(growable: false),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.status});

  final DeliveryStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (status) {
      case DeliveryStatus.sending:
        return Icon(Icons.schedule_rounded, size: 13, color: scheme.onSurfaceVariant);
      case DeliveryStatus.sent:
        return Icon(Icons.done_rounded, size: 14, color: scheme.onSurfaceVariant);
      case DeliveryStatus.delivered:
        return Icon(Icons.done_all_rounded, size: 14, color: scheme.onSurfaceVariant);
      case DeliveryStatus.read:
        return Icon(Icons.done_all_rounded, size: 14, color: scheme.primary);
      case DeliveryStatus.failed:
        return Icon(Icons.error_outline_rounded, size: 14, color: scheme.error);
    }
  }
}
