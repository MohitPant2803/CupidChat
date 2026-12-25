import 'package:flutter/material.dart';

import '../../addons/addon_registry.dart';
import '../../config/app_config.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/chat/chat_repository.dart';
import '../../core/models/chat_message.dart';
import '../settings/device_management_screen.dart';
import '../settings/safety_verification_screen.dart';

/// Main two-person E2EE conversation screen (Phase 3 core functionality).
/// Phase 4 adds replies, reactions, edit/delete, presence & typing; Phase 8
/// elevates the signature UI/feel polish.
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
  late final ChatRepository _repo;
  late final bool _ownsRepo;
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsRepo = widget.repositoryOverride == null;
    _repo = widget.repositoryOverride ?? ChatRepository(auth: widget.auth);
    _repo.addListener(_onMessagesChanged);
    _repo.start().then((_) => _repo.setConversationVisible(true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _repo.setConversationVisible(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      _repo.refresh();
    }
  }

  void _onMessagesChanged() {
    if (!mounted) return;
    setState(() {});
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _repo.setConversationVisible(false);
    _repo.removeListener(_onMessagesChanged);
    if (_ownsRepo) _repo.dispose();
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _composer.text;
    if (text.trim().isEmpty) return;
    _composer.clear();
    await _repo.sendTextMessage(text);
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
              _repo.isConnected
                  ? (_repo.peer != null ? 'Encrypted • connected' : 'Waiting for partner')
                  : 'Offline • local cache',
              style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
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
                            return _MessageBubble(
                              message: msg,
                              isMine: isMine,
                              onRetry: msg.deliveryStatus == DeliveryStatus.failed
                                  ? () => _repo.retryFailedMessage(msg.clientMsgId)
                                  : null,
                            );
                          },
                        ),
            ),
            const Divider(height: 1),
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
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: 'Message',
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
                    tooltip: 'Send',
                    icon: const Icon(Icons.send_rounded),
                    onPressed: _send,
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
    this.onRetry,
  });

  final ChatMessage message;
  final bool isMine;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final bubbleColor = isMine ? scheme.primaryContainer : scheme.surfaceContainerHighest;
    final fgColor = isMine ? scheme.onPrimaryContainer : scheme.onSurface;
    final localTime = message.createdAt.toLocal();
    final timeStr =
        '${localTime.hour.toString().padLeft(2, '0')}:${localTime.minute.toString().padLeft(2, '0')}';

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        child: InkWell(
          onTap: onRetry,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: message.deliveryStatus == DeliveryStatus.failed
                  ? scheme.errorContainer
                  : bubbleColor,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  message.text,
                  style: text.bodyMedium?.copyWith(
                    color: message.deliveryStatus == DeliveryStatus.failed
                        ? scheme.onErrorContainer
                        : fgColor,
                    fontStyle: (message.isDeleted || message.decryptionFailed)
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
