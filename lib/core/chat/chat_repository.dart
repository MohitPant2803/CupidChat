import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../config/app_config.dart';
import '../auth/auth_controller.dart';
import '../crypto/e2ee_key_service.dart';
import '../crypto/message_cipher.dart';
import '../media/media_service.dart';
import '../models/chat_message.dart';
import '../notifications/push_notification_service.dart';
import '../storage/local_chat_db.dart';
import '../storage/user_preferences_service.dart';

/// Manages E2EE messaging, SQLite caching, Realtime synchronization, offline
/// retry queue, privacy-safe push triggers, and real delivered/read receipts.
class ChatRepository extends ChangeNotifier {
  ChatRepository({
    required AuthController auth,
    E2eeKeyService? e2eeKeyService,
    MessageCipher? cipher,
    ChatCacheStore? cache,
    MediaService? mediaService,
    UserPreferencesService? preferencesService,
    PushNotificationService? pushService,
  })  : _auth = auth,
        _e2ee = e2eeKeyService ?? E2eeKeyService(),
        _cipher = cipher ?? MessageCipher(),
        _cache = cache ?? SqliteChatCacheStore(),
        _media = mediaService ?? MediaService(),
        _prefs = preferencesService ?? UserPreferencesService(),
        _push = pushService ?? PushNotificationService();

  final AuthController _auth;
  final E2eeKeyService _e2ee;
  final MessageCipher _cipher;
  final ChatCacheStore _cache;
  final MediaService _media;
  final UserPreferencesService _prefs;
  final PushNotificationService _push;
  final Uuid _uuid = const Uuid();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _flushingQueue = false;

  MediaService get mediaService => _media;
  UserPreferencesService get preferencesService => _prefs;

  SupabaseClient? _client;
  String? _activeClientToken;
  RealtimeChannel? _channel;
  Timer? _tokenRefreshTimer;
  bool _disposed = false;
  bool _conversationVisible = false;
  bool _isConnected = false;
  bool _isLoading = false;
  String? _lastError;
  PeerDeviceInfo? _peer;
  PeerActivity _peerActivity = PeerActivity.offline;
  bool _peerOnline = false;
  Timer? _activityResetTimer;
  Timer? _heartbeatTimer;
  DateTime? _lastTypingBroadcast;
  String? _localE2eePubB64;
  List<ChatMessage> _messages = const [];
  Map<String, List<MessageReaction>> _reactionsByMessageId = const {};

  bool get isConnected => _isConnected;
  bool get isLoading => _isLoading;
  String? get lastError => _lastError;
  PeerDeviceInfo? get peer => _peer;
  PeerActivity get peerActivity => _peerActivity;
  bool get peerOnline => _peerOnline;
  String? get localE2eePubB64 => _localE2eePubB64;
  List<ChatMessage> get messages => _messages;
  Map<String, List<MessageReaction>> get reactionsByMessageId => _reactionsByMessageId;

  List<MessageReaction> reactionsFor(String? serverMessageId) {
    if (serverMessageId == null) return const [];
    return _reactionsByMessageId[serverMessageId] ?? const [];
  }

  ChatMessage? findByServerId(String? serverMessageId) {
    if (serverMessageId == null) return null;
    for (final m in _messages) {
      if (m.id == serverMessageId) return m;
    }
    return null;
  }

  Future<void> setConversationVisible(bool visible) async {
    _conversationVisible = visible;
    if (visible) {
      await _push.clearMessageAlerts();
      await _markUnreadPeerMessagesRead();
    }
  }

  Future<SupabaseClient> _authedClient() async {
    final token = await _auth.ensureValidSessionToken();
    final existing = _client;
    if (existing != null) {
      if (_activeClientToken != token) {
        _activeClientToken = token;
        await existing.realtime.setAuth(token);
      }
      return existing;
    }

    // Use Supabase's native third-party accessToken callback so PostgREST,
    // Realtime WebSocket, and Storage ALL receive our custom ES256 device JWT
    // and never fall back to the anonymous publishable key.
    final client = SupabaseClient(
      AppConfig.supabaseUrl,
      AppConfig.supabaseAnonKey,
      accessToken: () => _auth.ensureValidSessionToken(),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    await client.realtime.setAuth(token);
    _client = client;
    _activeClientToken = token;
    return client;
  }

  Future<void> start() async {
    final session = _auth.session;
    if (session == null) return;

    _isLoading = true;
    _lastError = null;
    _notify();

    // Load local preferences and cache immediately so offline opens stay instant.
    await _prefs.load();
    await _push.initialize();
    _localE2eePubB64 = await _e2ee.getPublicKeyBase64();
    _messages = await _cache.getMessages(session.privateSpaceId);
    _reactionsByMessageId = await _cache.getReactions(session.privateSpaceId);
    _startConnectivityMonitor();
    _notify();

    if (!AppConfig.isBackendConfigured) {
      _isLoading = false;
      _isConnected = false;
      _lastError = 'App setup is incomplete. Showing saved messages.';
      _notify();
      return;
    }

    try {
      final client = await _authedClient();
      await _loadPeer(client, session.privateSpaceId, session.deviceId);
      await _syncMessagesAndReceipts(client, session.privateSpaceId, session.deviceId);
      await _subscribeRealtime(client, session.privateSpaceId, session.deviceId);
      _startHeartbeat();
      _startTokenRefreshTimer();
      _isConnected = true;
      await flushOfflineQueue();
    } catch (_) {
      _isConnected = false;
      _lastError = 'Offline. Showing saved messages.';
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
      await flushOfflineQueue();
    } catch (_) {
      _isConnected = false;
      _lastError = 'Offline. Will try again when you reconnect.';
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
        body: const {'text': 'Could not open this message.'},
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
        body: const {'text': 'Could not open this message.'},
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

    // Sync emoji reactions for the space.
    final reactionRows = await client
        .from('message_reactions')
        .select('message_id, private_space_id, device_id, emoji, created_at')
        .eq('private_space_id', spaceId);
    for (final raw in reactionRows) {
      await _cache.upsertReaction(MessageReaction.fromRow(Map<String, dynamic>.from(raw)));
    }

    _messages = await _cache.getMessages(spaceId);
    _reactionsByMessageId = await _cache.getReactions(spaceId);
    _notify();
  }

  Future<void> _subscribeRealtime(
    SupabaseClient client,
    String spaceId,
    String myDeviceId,
  ) async {
    await _channel?.unsubscribe();
    final channel = client.channel(
      'cupidchat:$spaceId',
      opts: const RealtimeChannelConfig(self: false),
    );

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
              if (payload.eventType == PostgresChangeEvent.insert &&
                  !_conversationVisible &&
                  _prefs.prefs.pushEnabled) {
                await _push.showNewMessageAlert(
                  playSound: _prefs.prefs.soundEnabled,
                  title: _peer?.deviceLabel ?? 'CupidChat',
                  body: 'New message',
                );
              }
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
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_reactions',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'private_space_id',
            value: spaceId,
          ),
          callback: (payload) async {
            if (payload.eventType == PostgresChangeEvent.delete) {
              final oldRec = payload.oldRecord;
              final msgId = oldRec['message_id'] as String?;
              final devId = oldRec['device_id'] as String?;
              if (msgId != null && devId != null) {
                await _cache.removeReaction(messageId: msgId, deviceId: devId);
              }
            } else {
              final rec = payload.newRecord;
              if (rec.isNotEmpty) {
                await _cache.upsertReaction(
                  MessageReaction.fromRow(Map<String, dynamic>.from(rec)),
                );
              }
            }
            _reactionsByMessageId = await _cache.getReactions(spaceId);
            _notify();
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'authorized_devices',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'private_space_id',
            value: spaceId,
          ),
          callback: (_) async {
            await _loadPeer(client, spaceId, myDeviceId);
            _notify();
          },
        )
        .onPresenceSync((_) {
          final state = channel.presenceState();
          var peerHere = false;
          for (final single in state) {
            for (final presence in single.presences) {
              if (presence.payload['device_id'] != myDeviceId) {
                peerHere = true;
              }
            }
          }
          _peerOnline = peerHere;
          if (_peerActivity == PeerActivity.offline && peerHere) {
            _peerActivity = PeerActivity.online;
          } else if (!peerHere) {
            _peerActivity = PeerActivity.offline;
          }
          _notify();
        })
        .onBroadcast(
          event: 'activity',
          callback: (payload) {
            if (payload['device_id'] == myDeviceId) return;
            final state = payload['state'] as String?;
            _activityResetTimer?.cancel();
            if (state == 'typing') {
              _peerActivity = PeerActivity.typing;
              _activityResetTimer = Timer(const Duration(seconds: 5), () {
                _peerActivity = _peerOnline ? PeerActivity.online : PeerActivity.offline;
                _notify();
              });
            } else if (state == 'recording_voice') {
              _peerActivity = PeerActivity.recordingVoice;
              _activityResetTimer = Timer(const Duration(seconds: 10), () {
                _peerActivity = _peerOnline ? PeerActivity.online : PeerActivity.offline;
                _notify();
              });
            } else {
              _peerActivity = _peerOnline ? PeerActivity.online : PeerActivity.offline;
            }
            _notify();
          },
        )
        .subscribe((status, error) async {
          if (status == RealtimeSubscribeStatus.subscribed && _prefs.prefs.showOnlineStatus) {
            await channel.track({
              'device_id': myDeviceId,
              'online_at': DateTime.now().toUtc().toIso8601String(),
            });
          } else if (status == RealtimeSubscribeStatus.channelError ||
              status == RealtimeSubscribeStatus.timedOut) {
            debugPrint('CupidChat Realtime status: $status (${error?.runtimeType ?? 'none'})');
          }
        });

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
    final allowReadReceipt = markRead && _prefs.prefs.sendReadReceipts;
    try {
      await client.from('message_receipts').upsert(
        {
          'message_id': messageId,
          'private_space_id': spaceId,
          'recipient_device_id': myDeviceId,
          'delivered_at': nowIso,
          if (allowReadReceipt) 'read_at': nowIso,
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
        await _markFailed(msg, 'Could not send right now. Please reconnect your phone.');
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
      final tok = await _auth.ensureValidSessionToken();
      unawaited(_push.notifyPeerNewMessage(bearerToken: tok));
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

  /// Toggle/change/remove this participant's single active reaction on a message.
  Future<void> toggleReaction(String serverMessageId, String emoji) async {
    final session = _auth.session;
    if (session == null) return;
    final currentList = reactionsFor(serverMessageId);
    MessageReaction? mine;
    for (final r in currentList) {
      if (r.deviceId == session.deviceId) {
        mine = r;
        break;
      }
    }

    final shouldRemove = mine != null && mine.emoji == emoji;
    if (shouldRemove) {
      await _cache.removeReaction(messageId: serverMessageId, deviceId: session.deviceId);
    } else {
      await _cache.upsertReaction(
        MessageReaction(
          messageId: serverMessageId,
          privateSpaceId: session.privateSpaceId,
          deviceId: session.deviceId,
          emoji: emoji,
          createdAt: DateTime.now().toUtc(),
        ),
      );
    }
    _reactionsByMessageId = await _cache.getReactions(session.privateSpaceId);
    _notify();

    try {
      final client = await _authedClient();
      if (shouldRemove) {
        await client
            .from('message_reactions')
            .delete()
            .eq('message_id', serverMessageId)
            .eq('device_id', session.deviceId);
      } else {
        await client.from('message_reactions').upsert(
          {
            'message_id': serverMessageId,
            'private_space_id': session.privateSpaceId,
            'device_id': session.deviceId,
            'emoji': emoji,
          },
          onConflict: 'message_id,device_id',
        );
      }
    } catch (_) {
      // Revert will happen cleanly on next sync if offline.
    }
  }

  /// Edit an existing own text message (re-encrypted with fresh salt/nonce).
  Future<void> editMessage(ChatMessage msg, String newText) async {
    final trimmed = newText.trim();
    final session = _auth.session;
    if (trimmed.isEmpty || session == null || msg.id == null) return;
    if (msg.senderDeviceId != session.deviceId || msg.isDeleted) return;

    final client = await _authedClient();
    final peer = _peer;
    final keyPair = await _e2ee.loadKeyPair();
    final myPub = _localE2eePubB64 ?? await _e2ee.getPublicKeyBase64();
    if (peer == null || keyPair == null || myPub == null) {
      throw StateError('Cannot edit message while encryption keys are unavailable.');
    }

    final updatedBody = {...msg.body, 'text': trimmed};
    final envelope = await _cipher.encryptMessage(
      localKeyPair: keyPair,
      localPubB64: myPub,
      peerPubB64: peer.e2eePublicKey,
      privateSpaceId: session.privateSpaceId,
      clientMsgId: msg.clientMsgId,
      messageType: msg.type.wireValue,
      body: updatedBody,
    );
    final now = DateTime.now().toUtc();
    await client
        .from('messages')
        .update({
          'encrypted_payload': envelope.toJson(),
          'edited_at': now.toIso8601String(),
        })
        .eq('id', msg.id!);

    await _cache.upsertMessage(msg.copyWith(body: updatedBody, editedAt: now));
    _messages = await _cache.getMessages(session.privateSpaceId);
    _notify();
  }

  /// Soft-delete an own message and scrub its ciphertext with an encrypted tombstone.
  Future<void> deleteMessage(ChatMessage msg) async {
    final session = _auth.session;
    if (session == null || msg.id == null || msg.senderDeviceId != session.deviceId) return;

    final client = await _authedClient();
    final peer = _peer;
    final keyPair = await _e2ee.loadKeyPair();
    final myPub = _localE2eePubB64 ?? await _e2ee.getPublicKeyBase64();
    if (peer == null || keyPair == null || myPub == null) {
      throw StateError('Cannot delete message right now.');
    }

    final tombstone = await _cipher.encryptMessage(
      localKeyPair: keyPair,
      localPubB64: myPub,
      peerPubB64: peer.e2eePublicKey,
      privateSpaceId: session.privateSpaceId,
      clientMsgId: msg.clientMsgId,
      messageType: msg.type.wireValue,
      body: const {'deleted': true},
    );
    final now = DateTime.now().toUtc();
    await client
        .from('messages')
        .update({
          'encrypted_payload': tombstone.toJson(),
          'deleted_at': now.toIso8601String(),
        })
        .eq('id', msg.id!);

    await _cache.upsertMessage(msg.copyWith(body: const {'text': ''}, deletedAt: now));
    _messages = await _cache.getMessages(session.privateSpaceId);
    _notify();
  }

  /// Encrypts and uploads a photo, video, voice note, or sticker, then inserts
  /// the E2EE message referencing the opaque Storage object & symmetric file key.
  Future<void> sendMediaMessage({
    required MessageType type,
    required Uint8List plainBytes,
    required String extension,
    String caption = '',
    String? replyTo,
    Map<String, dynamic> extraMetadata = const {},
  }) async {
    final session = _auth.session;
    if (session == null) throw StateError('Not paired.');

    final clientMsgId = _uuid.v4();
    final placeholder = ChatMessage(
      clientMsgId: clientMsgId,
      privateSpaceId: session.privateSpaceId,
      senderDeviceId: session.deviceId,
      type: type,
      body: {
        'text': caption,
        'uploading': true,
        'ext': extension,
        ...extraMetadata,
      },
      replyTo: replyTo,
      createdAt: DateTime.now().toUtc(),
      deliveryStatus: DeliveryStatus.sending,
    );
    await _cache.upsertMessage(placeholder);
    _messages = await _cache.getMessages(session.privateSpaceId);
    _notify();

    try {
      final token = await _auth.ensureValidSessionToken();
      final client = await _authedClient();
      if (_peer == null) {
        await _loadPeer(client, session.privateSpaceId, session.deviceId);
      }
      final peer = _peer;
      final keyPair = await _e2ee.loadKeyPair();
      final myPub = _localE2eePubB64 ?? await _e2ee.getPublicKeyBase64();
      if (peer == null || keyPair == null || myPub == null) {
        await _markFailed(placeholder, 'Waiting for your partner to connect.');
        return;
      }

      // 1. Create the message row first with encrypted metadata placeholder so
      //    media_files.message_id FK is satisfied immediately after upload.
      final tempEnvelope = await _cipher.encryptMessage(
        localKeyPair: keyPair,
        localPubB64: myPub,
        peerPubB64: peer.e2eePublicKey,
        privateSpaceId: session.privateSpaceId,
        clientMsgId: clientMsgId,
        messageType: type.wireValue,
        body: {'text': caption, 'uploading': true, 'ext': extension, ...extraMetadata},
      );
      final inserted = await client
          .from('messages')
          .upsert(
            {
              'private_space_id': session.privateSpaceId,
              'sender_device_id': session.deviceId,
              'client_msg_id': clientMsgId,
              'message_type': type.wireValue,
              'encrypted_payload': tempEnvelope.toJson(),
              if (replyTo != null) 'reply_to': replyTo,
            },
            onConflict: 'sender_device_id,client_msg_id',
          )
          .select('id, created_at')
          .single();

      final serverId = inserted['id'] as String;
      final createdAt = DateTime.parse(inserted['created_at'] as String).toUtc();

      // 2. Encrypt media bytes, PUT to private Storage, confirm UTC timestamp.
      final uploaded = await _media.encryptAndUpload(
        bearerToken: token,
        messageId: serverId,
        fileType: type,
        plainBytes: plainBytes,
      );

      // 3. Store the real mediaId + symmetric file key strictly inside the E2EE payload.
      final finalBody = <String, dynamic>{
        'text': caption,
        'mediaId': uploaded.mediaId,
        'mediaKey': uploaded.mediaKey.toJson(),
        'ext': extension,
        'size': uploaded.fileSize,
        if (uploaded.expiresAt != null) 'expiresAt': uploaded.expiresAt!.toUtc().toIso8601String(),
        ...extraMetadata,
      };
      final finalEnvelope = await _cipher.encryptMessage(
        localKeyPair: keyPair,
        localPubB64: myPub,
        peerPubB64: peer.e2eePublicKey,
        privateSpaceId: session.privateSpaceId,
        clientMsgId: clientMsgId,
        messageType: type.wireValue,
        body: finalBody,
      );
      await client
          .from('messages')
          .update({'encrypted_payload': finalEnvelope.toJson()})
          .eq('id', serverId);

      await _cache.upsertMessage(
        placeholder.copyWith(
          id: serverId,
          createdAt: createdAt,
          body: finalBody,
          deliveryStatus: DeliveryStatus.sent,
          clearError: true,
        ),
      );
      _isConnected = true;
      _messages = await _cache.getMessages(session.privateSpaceId);
      _notify();
      unawaited(_push.notifyPeerNewMessage(bearerToken: token));
    } catch (_) {
      await _markFailed(placeholder, 'Could not send right now. Please try again.');
    }
  }

  /// Downloads (if uncached) and decrypts a media message into app-private cache.
  Future<File> loadDecryptedMedia(ChatMessage message) async {
    final mediaId = message.body['mediaId'] as String?;
    final rawKey = message.body['mediaKey'];
    if (mediaId == null || rawKey is! Map) {
      throw StateError('Could not open this item.');
    }
    final key = EncryptedMediaKey.fromJson(Map<String, dynamic>.from(rawKey));
    final ext = (message.body['ext'] as String?) ?? 'bin';
    final token = await _auth.ensureValidSessionToken();
    return _media.getDecryptedCachedFile(
      bearerToken: token,
      mediaId: mediaId,
      mediaKey: key,
      extension: ext,
    );
  }

  /// Broadcast ephemeral typing indicator (never stored in DB).
  Future<void> broadcastActivity(String state) async {
    final session = _auth.session;
    final channel = _channel;
    if (session == null || channel == null) return;
    if (state == 'typing') {
      final now = DateTime.now();
      if (_lastTypingBroadcast != null &&
          now.difference(_lastTypingBroadcast!) < const Duration(seconds: 2)) {
        return;
      }
      _lastTypingBroadcast = now;
    }
    try {
      await channel.sendBroadcastMessage(
        event: 'activity',
        payload: {'device_id': session.deviceId, 'state': state},
      );
    } catch (_) {
      // Ephemeral indicator; safe to ignore transient drops.
    }
  }

  /// Retries all queued offline/failed text messages chronologically using their
  /// original `client_msg_id` so the backend UNIQUE constraint prevents duplicates.
  Future<void> flushOfflineQueue() async {
    final session = _auth.session;
    if (session == null || _flushingQueue || !AppConfig.isBackendConfigured) return;
    _flushingQueue = true;
    try {
      final pending = await _cache.getPendingOutgoing(
        privateSpaceId: session.privateSpaceId,
        senderDeviceId: session.deviceId,
      );
      for (final msg in pending) {
        await _transmitMessage(msg);
      }
    } finally {
      _flushingQueue = false;
    }
  }

  Future<void> savePreferencesAndSync(CupidPreferences next) async {
    final previousLabel = _prefs.prefs.displayLabel;
    await _prefs.update(next);
    final session = _auth.session;
    if (session == null || !AppConfig.isBackendConfigured) return;
    try {
      final client = await _authedClient();
      await client.from('user_preferences').upsert(
        {
          'device_id': session.deviceId,
          'notification_settings': next.toNotificationJson(),
          'privacy_settings': next.toPrivacyJson(),
          'media_settings': next.toMediaJson(),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'device_id',
      );
      if (next.displayLabel.trim().isNotEmpty && next.displayLabel != previousLabel) {
        await client.rpc('update_device_label', params: {'p_label': next.displayLabel.trim()});
      }
      if (!next.showOnlineStatus) {
        await _channel?.untrack();
      } else {
        await _channel?.track({
          'device_id': session.deviceId,
          'online_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
    } catch (_) {
      // Preferences stay saved locally and retry on next change/sync.
    }
  }

  void _startConnectivityMonitor() {
    _connectivitySub?.cancel();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online && !_isConnected) {
        refresh();
      } else if (!online) {
        _isConnected = false;
        _notify();
      }
    });
  }

  void _startTokenRefreshTimer() {
    _tokenRefreshTimer?.cancel();
    // Custom ES256 JWTs expire in 30m; refresh every 20m so Realtime stays authorized.
    _tokenRefreshTimer = Timer.periodic(const Duration(minutes: 20), (_) async {
      try {
        await _authedClient();
      } catch (_) {
        // Will retry cleanly on next reconnect/resume.
      }
    });
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _touchLastSeen();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 60), (_) => _touchLastSeen());
  }

  Future<void> _touchLastSeen() async {
    if (!_prefs.prefs.showOnlineStatus) return;
    final client = _client;
    if (client == null) return;
    try {
      await client.rpc('touch_last_seen');
    } catch (_) {
      // Safe to ignore when offline.
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _connectivitySub?.cancel();
    _tokenRefreshTimer?.cancel();
    _activityResetTimer?.cancel();
    _heartbeatTimer?.cancel();
    _channel?.unsubscribe();
    _client?.dispose();
    super.dispose();
  }
}
