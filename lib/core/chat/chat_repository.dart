import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../config/app_config.dart';
import '../auth/auth_controller.dart';
import '../crypto/e2ee_key_service.dart';
import '../crypto/message_cipher.dart';
import '../models/chat_message.dart';
import '../storage/local_chat_db.dart';

/// Manages E2EE messaging, SQLite caching, Realtime synchronization, and real
/// delivered/read receipts for the single private conversation.
class ChatRepository extends ChangeNotifier {
  ChatRepository({
    required AuthController auth,
    E2eeKeyService? e2eeKeyService,
    MessageCipher? cipher,
    ChatCacheStore? cache,
  })  : _auth = auth,
        _e2ee = e2eeKeyService ?? E2eeKeyService(),
        _cipher = cipher ?? MessageCipher(),
        _cache = cache ?? SqliteChatCacheStore();

  final AuthController _auth;
  final E2eeKeyService _e2ee;
  final MessageCipher _cipher;
  final ChatCacheStore _cache;
  final Uuid _uuid = const Uuid();

  SupabaseClient? _client;
  RealtimeChannel? _channel;
  bool _disposed = false;
  bool _conversationVisible = false;
  bool _isConnected = false;
  bool _isLoading = false;
  String? _lastError;
  PeerDeviceInfo? _peer;
  String? _localE2eePubB64;
  List<ChatMessage> _messages = const [];

  bool get isConnected => _isConnected;
  bool get isLoading => _isLoading;
  String? get lastError => _lastError;
  PeerDeviceInfo? get peer => _peer;
  String? get localE2eePubB64 => _localE2eePubB64;
  List<ChatMessage> get messages => _messages;

  Future<void> setConversationVisible(bool visible) async {
    _conversationVisible = visible;
    if (visible) {
      await _markUnreadPeerMessagesRead();
    }
  }

  Future<SupabaseClient> _authedClient() async {
    final token = await _auth.ensureValidSessionToken();
    _client = SupabaseClient(
      AppConfig.supabaseUrl,
      AppConfig.supabaseAnonKey,
      headers: {'Authorization': 'Bearer $token'},
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    return _client!;
  }

  Future<void> start() async {
    final session = _auth.session;
    if (session == null) return;

    _isLoading = true;
    _lastError = null;
    _notify();

    // Load local cache immediately so offline opens remain responsive.
    _localE2eePubB64 = await _e2ee.getPublicKeyBase64();
    _messages = await _cache.getMessages(session.privateSpaceId);
    _notify();

    if (!AppConfig.isBackendConfigured) {
      _isLoading = false;
      _isConnected = false;
      _lastError = 'Backend not configured. Messages remain cached locally.';
      _notify();
      return;
    }

    try {
      final client = await _authedClient();
      await _loadPeer(client, session.privateSpaceId, session.deviceId);
      await _syncMessagesAndReceipts(client, session.privateSpaceId, session.deviceId);
      await _subscribeRealtime(client, session.privateSpaceId, session.deviceId);
      _isConnected = true;
    } catch (_) {
      _isConnected = false;
      _lastError = 'Offline or unable to sync right now. Cached messages are shown.';
    } finally {
      _isLoading = false;
      _notify();
    }
  }

  Future<void> refresh() async {
    final session = _auth.session;
    if (session == null || !AppConfig.isBackendConfigured) return;
    try {
      final client = await _authedClient();
      await _loadPeer(client, session.privateSpaceId, session.deviceId);
      await _syncMessagesAndReceipts(client, session.privateSpaceId, session.deviceId);
      if (_channel == null) {
        await _subscribeRealtime(client, session.privateSpaceId, session.deviceId);
      }
      _isConnected = true;
      _lastError = null;
    } catch (_) {
      _isConnected = false;
      _lastError = 'Unable to reach server. Retrying when online.';
    }
    _notify();
  }

  Future<void> _loadPeer(
    SupabaseClient client,
    String spaceId,
    String myDeviceId,
  ) async {
    final rows = await client
        .from('authorized_devices')
        .select('id, participant_slot, e2ee_public_key, device_label, device_status, last_seen_at')
        .eq('private_space_id', spaceId)
        .eq('device_status', 'active')
        .neq('id', myDeviceId)
        .limit(1);

    if (rows.isNotEmpty) {
      _peer = PeerDeviceInfo.fromRow(rows.first);
    } else {
      _peer = null;
    }
  }

  Future<ChatMessage> _decryptRow(Map<String, dynamic> row, String myDeviceId) async {
    final clientMsgId = row['client_msg_id'] as String;
    final spaceId = row['private_space_id'] as String;
    final senderId = row['sender_device_id'] as String;
    final typeWire = row['message_type'] as String;
    final createdAt = DateTime.parse(row['created_at'] as String).toUtc();
    final editedAt =
        row['edited_at'] != null ? DateTime.parse(row['edited_at'] as String).toUtc() : null;
    final deletedAt =
        row['deleted_at'] != null ? DateTime.parse(row['deleted_at'] as String).toUtc() : null;

    var status = senderId == myDeviceId ? DeliveryStatus.sent : DeliveryStatus.delivered;
    final keyPair = await _e2ee.loadKeyPair();
    final myPub = _localE2eePubB64 ?? await _e2ee.getPublicKeyBase64();

    if (deletedAt != null) {
      return ChatMessage(
        id: row['id'] as String,
        clientMsgId: clientMsgId,
        privateSpaceId: spaceId,
        senderDeviceId: senderId,
        type: MessageType.fromWire(typeWire),
        body: const {'text': ''},
        replyTo: row['reply_to'] as String?,
        createdAt: createdAt,
        editedAt: editedAt,
        deletedAt: deletedAt,
        deliveryStatus: status,
      );
    }

    if (keyPair == null || myPub == null) {
      return ChatMessage(
        id: row['id'] as String,
        clientMsgId: clientMsgId,
        privateSpaceId: spaceId,
        senderDeviceId: senderId,
        type: MessageType.fromWire(typeWire),
        body: const {'text': 'Unable to decrypt: local key missing'},
        replyTo: row['reply_to'] as String?,
        createdAt: createdAt,
        editedAt: editedAt,
        deletedAt: deletedAt,
        deliveryStatus: status,
        decryptionFailed: true,
      );
    }

    try {
      final envelope = EncryptedEnvelope.fromJson(
        Map<String, dynamic>.from(row['encrypted_payload'] as Map),
      );
      final body = await _cipher.decryptMessage(
        localKeyPair: keyPair,
        localPubB64: myPub,
        envelope: envelope,
        privateSpaceId: spaceId,
        clientMsgId: clientMsgId,
        messageType: typeWire,
      );
      return ChatMessage(
        id: row['id'] as String,
        clientMsgId: clientMsgId,
        privateSpaceId: spaceId,
        senderDeviceId: senderId,
        type: MessageType.fromWire(typeWire),
        body: body,
        replyTo: row['reply_to'] as String?,
        createdAt: createdAt,
        editedAt: editedAt,
        deletedAt: deletedAt,
        deliveryStatus: status,
      );
    } catch (_) {
      return ChatMessage(
        id: row['id'] as String,
        clientMsgId: clientMsgId,
        privateSpaceId: spaceId,
        senderDeviceId: senderId,
        type: MessageType.fromWire(typeWire),
        body: const {'text': 'Message could not be decrypted'},
        replyTo: row['reply_to'] as String?,
        createdAt: createdAt,
        editedAt: editedAt,
        deletedAt: deletedAt,
        deliveryStatus: status,
        decryptionFailed: true,
      );
    }
  }

  Future<void> _syncMessagesAndReceipts(
    SupabaseClient client,
    String spaceId,
    String myDeviceId,
  ) async {
    final rows = await client
        .from('messages')
        .select(
          'id, private_space_id, sender_device_id, client_msg_id, message_type, '
          'encrypted_payload, reply_to, created_at, edited_at, deleted_at',
        )
        .eq('private_space_id', spaceId)
        .order('created_at', ascending: true)
        .limit(200);

    DateTime? latest;
    for (final raw in rows) {
      final msg = await _decryptRow(Map<String, dynamic>.from(raw), myDeviceId);
      await _cache.upsertMessage(msg);
      if (latest == null || msg.createdAt.isAfter(latest)) {
        latest = msg.createdAt;
      }
      if (msg.senderDeviceId != myDeviceId && msg.id != null) {
        await _sendReceipt(
          client: client,
          spaceId: spaceId,
          messageId: msg.id!,
          myDeviceId: myDeviceId,
          markRead: _conversationVisible,
        );
      }
    }

    // Apply real peer receipts onto our sent messages.
    final receiptRows = await client
        .from('message_receipts')
        .select('message_id, recipient_device_id, delivered_at, read_at')
        .eq('private_space_id', spaceId)
        .neq('recipient_device_id', myDeviceId);

    for (final r in receiptRows) {
      final serverId = r['message_id'] as String;
      if (r['read_at'] != null) {
        await _cache.updateDeliveryByServerId(
          serverMessageId: serverId,
          status: DeliveryStatus.read,
        );
      } else if (r['delivered_at'] != null) {
        await _cache.updateDeliveryByServerId(
          serverMessageId: serverId,
          status: DeliveryStatus.delivered,
        );
      }
    }

    if (latest != null) {
      await _cache.setLastSyncedAt(spaceId, latest);
    }
    _messages = await _cache.getMessages(spaceId);
    _notify();
  }

  Future<void> _subscribeRealtime(
    SupabaseClient client,
    String spaceId,
    String myDeviceId,
  ) async {
    await _channel?.unsubscribe();
    final channel = client.channel('cupidchat:$spaceId');

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'private_space_id',
            value: spaceId,
          ),
          callback: (payload) async {
            final record = payload.newRecord;
            if (record.isEmpty) return;
            final msg = await _decryptRow(Map<String, dynamic>.from(record), myDeviceId);
            await _cache.upsertMessage(msg);
            if (msg.senderDeviceId != myDeviceId && msg.id != null) {
              await _sendReceipt(
                client: client,
                spaceId: spaceId,
                messageId: msg.id!,
                myDeviceId: myDeviceId,
                markRead: _conversationVisible,
              );
            }
            _messages = await _cache.getMessages(spaceId);
            _notify();
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_receipts',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'private_space_id',
            value: spaceId,
          ),
          callback: (payload) async {
            final record = payload.newRecord;
            if (record.isEmpty) return;
            if (record['recipient_device_id'] == myDeviceId) return;
            final serverId = record['message_id'] as String?;
            if (serverId == null) return;
            if (record['read_at'] != null) {
              await _cache.updateDeliveryByServerId(
                serverMessageId: serverId,
                status: DeliveryStatus.read,
              );
            } else if (record['delivered_at'] != null) {
              await _cache.updateDeliveryByServerId(
                serverMessageId: serverId,
                status: DeliveryStatus.delivered,
              );
            }
            _messages = await _cache.getMessages(spaceId);
            _notify();
          },
        )
        .subscribe();

    _channel = channel;
  }

  Future<void> _sendReceipt({
    required SupabaseClient client,
    required String spaceId,
    required String messageId,
    required String myDeviceId,
    required bool markRead,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    try {
      await client.from('message_receipts').upsert(
        {
          'message_id': messageId,
          'private_space_id': spaceId,
          'recipient_device_id': myDeviceId,
          'delivered_at': nowIso,
          if (markRead) 'read_at': nowIso,
        },
        onConflict: 'message_id,recipient_device_id',
      );
    } catch (_) {
      // Non-fatal: will retry on next sync.
    }
  }

  Future<void> _markUnreadPeerMessagesRead() async {
    final session = _auth.session;
    final client = _client;
    if (session == null || client == null) return;
    for (final msg in _messages) {
      if (msg.senderDeviceId != session.deviceId &&
          msg.id != null &&
          msg.deliveryStatus != DeliveryStatus.read) {
        await _sendReceipt(
          client: client,
          spaceId: session.privateSpaceId,
          messageId: msg.id!,
          myDeviceId: session.deviceId,
          markRead: true,
        );
      }
    }
  }

  /// Sends an E2EE text message with optimistic local storage and real server status.
  Future<void> sendTextMessage(String text, {String? replyTo}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final session = _auth.session;
    if (session == null) throw StateError('Not paired.');

    final clientMsgId = _uuid.v4();
    final localMsg = ChatMessage(
      clientMsgId: clientMsgId,
      privateSpaceId: session.privateSpaceId,
      senderDeviceId: session.deviceId,
      type: MessageType.text,
      body: {'text': trimmed},
      replyTo: replyTo,
      createdAt: DateTime.now().toUtc(),
      deliveryStatus: DeliveryStatus.sending,
    );

    await _cache.upsertMessage(localMsg);
    _messages = await _cache.getMessages(session.privateSpaceId);
    _notify();

    await _transmitMessage(localMsg);
  }

  /// Retries a previously failed outgoing message using the SAME `client_msg_id`
  /// so the server's UNIQUE constraint prevents duplicate sends.
  Future<void> retryFailedMessage(String clientMsgId) async {
    final existing = await _cache.getByClientMsgId(clientMsgId);
    if (existing == null) return;
    final pending = existing.copyWith(
      deliveryStatus: DeliveryStatus.sending,
      clearError: true,
    );
    await _cache.upsertMessage(pending);
    _messages = await _cache.getMessages(existing.privateSpaceId);
    _notify();
    await _transmitMessage(pending);
  }

  Future<void> _transmitMessage(ChatMessage msg) async {
    final session = _auth.session;
    if (session == null) return;

    try {
      final client = await _authedClient();
      if (_peer == null) {
        await _loadPeer(client, session.privateSpaceId, session.deviceId);
      }
      final peer = _peer;
      if (peer == null) {
        await _markFailed(msg, 'Waiting for your partner to connect.');
        return;
      }

      final keyPair = await _e2ee.loadKeyPair();
      final myPub = _localE2eePubB64 ?? await _e2ee.getPublicKeyBase64();
      if (keyPair == null || myPub == null) {
        await _markFailed(msg, 'Local encryption key missing.');
        return;
      }

      final envelope = await _cipher.encryptMessage(
        localKeyPair: keyPair,
        localPubB64: myPub,
        peerPubB64: peer.e2eePublicKey,
        privateSpaceId: session.privateSpaceId,
        clientMsgId: msg.clientMsgId,
        messageType: msg.type.wireValue,
        body: msg.body,
      );

      final inserted = await client
          .from('messages')
          .upsert(
            {
              'private_space_id': session.privateSpaceId,
              'sender_device_id': session.deviceId,
              'client_msg_id': msg.clientMsgId,
              'message_type': msg.type.wireValue,
              'encrypted_payload': envelope.toJson(),
              if (msg.replyTo != null) 'reply_to': msg.replyTo,
            },
            onConflict: 'sender_device_id,client_msg_id',
          )
          .select('id, created_at')
          .single();

      await _cache.upsertMessage(
        msg.copyWith(
          id: inserted['id'] as String,
          createdAt: DateTime.parse(inserted['created_at'] as String).toUtc(),
          deliveryStatus: DeliveryStatus.sent,
          clearError: true,
        ),
      );
      _isConnected = true;
      _messages = await _cache.getMessages(session.privateSpaceId);
      _notify();
    } catch (_) {
      await _markFailed(msg, 'Not sent — tap to retry.');
    }
  }

  Future<void> _markFailed(ChatMessage msg, String reason) async {
    await _cache.upsertMessage(
      msg.copyWith(
        deliveryStatus: DeliveryStatus.failed,
        errorText: reason,
      ),
    );
    _messages = await _cache.getMessages(msg.privateSpaceId);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _channel?.unsubscribe();
    super.dispose();
  }
}
