import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/chat_message.dart';

/// Storage abstraction so unit tests can run in memory without SQLite platform channels.
abstract class ChatCacheStore {
  Future<List<ChatMessage>> getMessages(String privateSpaceId, {int limit = 200});
  Future<List<ChatMessage>> getPendingOutgoing({
    required String privateSpaceId,
    required String senderDeviceId,
  });
  Future<void> upsertMessage(ChatMessage message);
  Future<void> updateDeliveryByServerId({
    required String serverMessageId,
    required DeliveryStatus status,
  });
  Future<ChatMessage?> getByClientMsgId(String clientMsgId);
  Future<DateTime?> getLastSyncedAt(String privateSpaceId);
  Future<void> setLastSyncedAt(String privateSpaceId, DateTime timestamp);
  Future<Map<String, List<MessageReaction>>> getReactions(String privateSpaceId);
  Future<void> upsertReaction(MessageReaction reaction);
  Future<void> removeReaction({required String messageId, required String deviceId});
  Future<void> clearAll();
}

/// Pure in-memory implementation used for automated tests.
class InMemoryChatCacheStore implements ChatCacheStore {
  final Map<String, ChatMessage> _byClientId = {};
  final Map<String, DateTime> _syncCursor = {};
  final Map<String, Map<String, MessageReaction>> _reactionsByMsg = {};

  @override
  Future<List<ChatMessage>> getMessages(String privateSpaceId, {int limit = 200}) async {
    final list = _byClientId.values
        .where((m) => m.privateSpaceId == privateSpaceId)
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (list.length <= limit) return list;
    return list.sublist(list.length - limit);
  }

  @override
  Future<List<ChatMessage>> getPendingOutgoing({
    required String privateSpaceId,
    required String senderDeviceId,
  }) async {
    final pending = _byClientId.values
        .where(
          (m) =>
              m.privateSpaceId == privateSpaceId &&
              m.senderDeviceId == senderDeviceId &&
              m.type == MessageType.text &&
              (m.deliveryStatus == DeliveryStatus.sending ||
                  m.deliveryStatus == DeliveryStatus.failed),
        )
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return pending;
  }

  @override
  Future<void> upsertMessage(ChatMessage message) async {
    final existing = _byClientId[message.clientMsgId];
    if (existing == null) {
      _byClientId[message.clientMsgId] = message;
      return;
    }
    final mergedStatus = DeliveryStatus.pickHigher(existing.deliveryStatus, message.deliveryStatus);
    _byClientId[message.clientMsgId] = message.copyWith(
      id: message.id ?? existing.id,
      deliveryStatus: mergedStatus,
      createdAt: message.id != null ? message.createdAt : existing.createdAt,
    );
  }

  @override
  Future<void> updateDeliveryByServerId({
    required String serverMessageId,
    required DeliveryStatus status,
  }) async {
    for (final entry in _byClientId.entries) {
      if (entry.value.id == serverMessageId) {
        _byClientId[entry.key] = entry.value.copyWith(
          deliveryStatus: DeliveryStatus.pickHigher(entry.value.deliveryStatus, status),
        );
        return;
      }
    }
  }

  @override
  Future<ChatMessage?> getByClientMsgId(String clientMsgId) async => _byClientId[clientMsgId];

  @override
  Future<DateTime?> getLastSyncedAt(String privateSpaceId) async => _syncCursor[privateSpaceId];

  @override
  Future<void> setLastSyncedAt(String privateSpaceId, DateTime timestamp) async {
    _syncCursor[privateSpaceId] = timestamp.toUtc();
  }

  @override
  Future<Map<String, List<MessageReaction>>> getReactions(String privateSpaceId) async {
    final result = <String, List<MessageReaction>>{};
    for (final entry in _reactionsByMsg.entries) {
      final list = entry.value.values
          .where((r) => r.privateSpaceId == privateSpaceId)
          .toList(growable: false);
      if (list.isNotEmpty) result[entry.key] = list;
    }
    return result;
  }

  @override
  Future<void> upsertReaction(MessageReaction reaction) async {
    final map = _reactionsByMsg.putIfAbsent(reaction.messageId, () => {});
    // Enforces 1 active reaction per participant per message.
    map[reaction.deviceId] = reaction;
  }

  @override
  Future<void> removeReaction({required String messageId, required String deviceId}) async {
    final map = _reactionsByMsg[messageId];
    if (map == null) return;
    map.remove(deviceId);
    if (map.isEmpty) _reactionsByMsg.remove(messageId);
  }

  @override
  Future<void> clearAll() async {
    _byClientId.clear();
    _syncCursor.clear();
    _reactionsByMsg.clear();
  }
}

/// Persistent SQLite cache for conversation history, receipts, and offline queue.
class SqliteChatCacheStore implements ChatCacheStore {
  SqliteChatCacheStore();

  static const String _dbName = 'cupidchat_cache_v1.db';
  Database? _db;

  Future<void> _createReactionsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cached_reactions (
        message_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        private_space_id TEXT NOT NULL,
        emoji TEXT NOT NULL,
        created_at TEXT NOT NULL,
        PRIMARY KEY (message_id, device_id)
      )
    ''');
  }

  Future<Database> _open() async {
    if (_db != null) return _db!;
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, _dbName);
    _db = await openDatabase(
      dbPath,
      version: 2,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE cached_messages (
            client_msg_id TEXT PRIMARY KEY,
            server_id TEXT UNIQUE,
            private_space_id TEXT NOT NULL,
            sender_device_id TEXT NOT NULL,
            message_type TEXT NOT NULL,
            body_json TEXT NOT NULL,
            reply_to TEXT,
            created_at TEXT NOT NULL,
            edited_at TEXT,
            deleted_at TEXT,
            delivery_status TEXT NOT NULL,
            decryption_failed INTEGER NOT NULL DEFAULT 0,
            error_text TEXT
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_cached_space_created ON cached_messages (private_space_id, created_at)',
        );
        await db.execute('''
          CREATE TABLE sync_state (
            private_space_id TEXT PRIMARY KEY,
            last_synced_at TEXT NOT NULL
          )
        ''');
        await _createReactionsTable(db);
      },
      onUpgrade: (db, oldVersion, _) async {
        if (oldVersion < 2) {
          await _createReactionsTable(db);
        }
      },
    );
    return _db!;
  }

  ChatMessage _fromRow(Map<String, Object?> row) => ChatMessage(
        id: row['server_id'] as String?,
        clientMsgId: row['client_msg_id'] as String,
        privateSpaceId: row['private_space_id'] as String,
        senderDeviceId: row['sender_device_id'] as String,
        type: MessageType.fromWire(row['message_type'] as String),
        body: jsonDecode(row['body_json'] as String) as Map<String, dynamic>,
        replyTo: row['reply_to'] as String?,
        createdAt: DateTime.parse(row['created_at'] as String).toUtc(),
        editedAt: row['edited_at'] != null ? DateTime.parse(row['edited_at'] as String).toUtc() : null,
        deletedAt:
            row['deleted_at'] != null ? DateTime.parse(row['deleted_at'] as String).toUtc() : null,
        deliveryStatus: DeliveryStatus.fromWire(row['delivery_status'] as String),
        decryptionFailed: (row['decryption_failed'] as int? ?? 0) == 1,
        errorText: row['error_text'] as String?,
      );

  @override
  Future<List<ChatMessage>> getMessages(String privateSpaceId, {int limit = 200}) async {
    final db = await _open();
    final rows = await db.query(
      'cached_messages',
      where: 'private_space_id = ?',
      whereArgs: [privateSpaceId],
      orderBy: 'created_at ASC',
      limit: limit,
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  @override
  Future<List<ChatMessage>> getPendingOutgoing({
    required String privateSpaceId,
    required String senderDeviceId,
  }) async {
    final db = await _open();
    final rows = await db.query(
      'cached_messages',
      where:
          'private_space_id = ? AND sender_device_id = ? AND message_type = ? AND delivery_status IN (?, ?)',
      whereArgs: [
        privateSpaceId,
        senderDeviceId,
        MessageType.text.wireValue,
        DeliveryStatus.sending.wireValue,
        DeliveryStatus.failed.wireValue,
      ],
      orderBy: 'created_at ASC',
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  @override
  Future<void> upsertMessage(ChatMessage message) async {
    final db = await _open();
    final existing = await getByClientMsgId(message.clientMsgId);
    final mergedStatus = existing == null
        ? message.deliveryStatus
        : DeliveryStatus.pickHigher(existing.deliveryStatus, message.deliveryStatus);

    await db.insert(
      'cached_messages',
      {
        'client_msg_id': message.clientMsgId,
        'server_id': message.id ?? existing?.id,
        'private_space_id': message.privateSpaceId,
        'sender_device_id': message.senderDeviceId,
        'message_type': message.type.wireValue,
        'body_json': jsonEncode(message.body),
        'reply_to': message.replyTo,
        'created_at': (message.id != null ? message.createdAt : (existing?.createdAt ?? message.createdAt))
            .toUtc()
            .toIso8601String(),
        'edited_at': message.editedAt?.toUtc().toIso8601String(),
        'deleted_at': message.deletedAt?.toUtc().toIso8601String(),
        'delivery_status': mergedStatus.wireValue,
        'decryption_failed': message.decryptionFailed ? 1 : 0,
        'error_text': message.errorText,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> updateDeliveryByServerId({
    required String serverMessageId,
    required DeliveryStatus status,
  }) async {
    final db = await _open();
    final rows = await db.query(
      'cached_messages',
      columns: ['delivery_status'],
      where: 'server_id = ?',
      whereArgs: [serverMessageId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final current = DeliveryStatus.fromWire(rows.first['delivery_status'] as String);
    final next = DeliveryStatus.pickHigher(current, status);
    await db.update(
      'cached_messages',
      {'delivery_status': next.wireValue},
      where: 'server_id = ?',
      whereArgs: [serverMessageId],
    );
  }

  @override
  Future<ChatMessage?> getByClientMsgId(String clientMsgId) async {
    final db = await _open();
    final rows = await db.query(
      'cached_messages',
      where: 'client_msg_id = ?',
      whereArgs: [clientMsgId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _fromRow(rows.first);
  }

  @override
  Future<DateTime?> getLastSyncedAt(String privateSpaceId) async {
    final db = await _open();
    final rows = await db.query(
      'sync_state',
      where: 'private_space_id = ?',
      whereArgs: [privateSpaceId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DateTime.parse(rows.first['last_synced_at'] as String).toUtc();
  }

  @override
  Future<void> setLastSyncedAt(String privateSpaceId, DateTime timestamp) async {
    final db = await _open();
    await db.insert(
      'sync_state',
      {
        'private_space_id': privateSpaceId,
        'last_synced_at': timestamp.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<Map<String, List<MessageReaction>>> getReactions(String privateSpaceId) async {
    final db = await _open();
    final rows = await db.query(
      'cached_reactions',
      where: 'private_space_id = ?',
      whereArgs: [privateSpaceId],
    );
    final grouped = <String, List<MessageReaction>>{};
    for (final row in rows) {
      final reaction = MessageReaction(
        messageId: row['message_id'] as String,
        privateSpaceId: row['private_space_id'] as String,
        deviceId: row['device_id'] as String,
        emoji: row['emoji'] as String,
        createdAt: DateTime.parse(row['created_at'] as String).toUtc(),
      );
      grouped.putIfAbsent(reaction.messageId, () => []).add(reaction);
    }
    return grouped;
  }

  @override
  Future<void> upsertReaction(MessageReaction reaction) async {
    final db = await _open();
    await db.insert(
      'cached_reactions',
      {
        'message_id': reaction.messageId,
        'device_id': reaction.deviceId,
        'private_space_id': reaction.privateSpaceId,
        'emoji': reaction.emoji,
        'created_at': reaction.createdAt.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> removeReaction({required String messageId, required String deviceId}) async {
    final db = await _open();
    await db.delete(
      'cached_reactions',
      where: 'message_id = ? AND device_id = ?',
      whereArgs: [messageId, deviceId],
    );
  }

  @override
  Future<void> clearAll() async {
    final db = await _open();
    await db.delete('cached_messages');
    await db.delete('cached_reactions');
    await db.delete('sync_state');
  }
}
