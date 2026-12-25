enum MessageType {
  text('text'),
  photo('photo'),
  video('video'),
  voiceNote('voice_note'),
  sticker('sticker');

  const MessageType(this.wireValue);
  final String wireValue;

  static MessageType fromWire(String value) => MessageType.values.firstWhere(
        (t) => t.wireValue == value,
        orElse: () => MessageType.text,
      );
}

/// Real delivery state driven strictly by actual server/device events.
enum DeliveryStatus {
  sending('sending', 0),
  failed('failed', 0),
  sent('sent', 1),
  delivered('delivered', 2),
  read('read', 3);

  const DeliveryStatus(this.wireValue, this.rank);
  final String wireValue;
  final int rank;

  static DeliveryStatus fromWire(String value) => DeliveryStatus.values.firstWhere(
        (s) => s.wireValue == value,
        orElse: () => DeliveryStatus.sending,
      );

  /// Monotonic transition: never downgrade a confirmed receipt (e.g. read -> sent).
  static DeliveryStatus pickHigher(DeliveryStatus a, DeliveryStatus b) =>
      b.rank >= a.rank ? b : a;
}

class ChatMessage {
  const ChatMessage({
    required this.clientMsgId,
    required this.privateSpaceId,
    required this.senderDeviceId,
    required this.type,
    required this.body,
    required this.createdAt,
    required this.deliveryStatus,
    this.id,
    this.replyTo,
    this.editedAt,
    this.deletedAt,
    this.decryptionFailed = false,
    this.errorText,
  });

  final String? id;
  final String clientMsgId;
  final String privateSpaceId;
  final String senderDeviceId;
  final MessageType type;
  final Map<String, dynamic> body;
  final String? replyTo;
  final DateTime createdAt;
  final DateTime? editedAt;
  final DateTime? deletedAt;
  final DeliveryStatus deliveryStatus;
  final bool decryptionFailed;
  final String? errorText;

  bool get isDeleted => deletedAt != null;
  bool get isEdited => editedAt != null && !isDeleted;
  bool get isMediaExpired => (body['mediaExpired'] as bool?) ?? false;
  String get text => isDeleted
      ? 'This message was deleted'
      : isMediaExpired
          ? 'Expired media'
          : ((body['text'] as String?) ?? '');

  /// Short single-line summary used inside quoted reply previews.
  String get replyPreviewText {
    if (isDeleted) return 'Original message was deleted';
    if (isMediaExpired) return 'Expired media';
    switch (type) {
      case MessageType.photo:
        return text.isNotEmpty ? 'Photo: $text' : 'Photo';
      case MessageType.video:
        return text.isNotEmpty ? 'Video: $text' : 'Video';
      case MessageType.voiceNote:
        return 'Voice note';
      case MessageType.sticker:
        return 'Sticker';
      case MessageType.text:
        return text;
    }
  }

  ChatMessage copyWith({
    String? id,
    Map<String, dynamic>? body,
    DateTime? createdAt,
    DateTime? editedAt,
    DateTime? deletedAt,
    DeliveryStatus? deliveryStatus,
    bool? decryptionFailed,
    String? errorText,
    bool clearError = false,
  }) =>
      ChatMessage(
        id: id ?? this.id,
        clientMsgId: clientMsgId,
        privateSpaceId: privateSpaceId,
        senderDeviceId: senderDeviceId,
        type: type,
        body: body ?? this.body,
        replyTo: replyTo,
        createdAt: createdAt ?? this.createdAt,
        editedAt: editedAt ?? this.editedAt,
        deletedAt: deletedAt ?? this.deletedAt,
        deliveryStatus: deliveryStatus ?? this.deliveryStatus,
        decryptionFailed: decryptionFailed ?? this.decryptionFailed,
        errorText: clearError ? null : (errorText ?? this.errorText),
      );
}

class PeerDeviceInfo {
  const PeerDeviceInfo({
    required this.deviceId,
    required this.participantSlot,
    required this.e2eePublicKey,
    required this.deviceLabel,
    required this.deviceStatus,
    this.lastSeenAt,
  });

  final String deviceId;
  final String participantSlot;
  final String e2eePublicKey;
  final String deviceLabel;
  final String deviceStatus;
  final DateTime? lastSeenAt;

  bool get isActive => deviceStatus == 'active';

  static PeerDeviceInfo fromRow(Map<String, dynamic> row) => PeerDeviceInfo(
        deviceId: row['id'] as String,
        participantSlot: row['participant_slot'] as String,
        e2eePublicKey: row['e2ee_public_key'] as String,
        deviceLabel: (row['device_label'] as String?) ?? 'Partner device',
        deviceStatus: (row['device_status'] as String?) ?? 'unknown',
        lastSeenAt: row['last_seen_at'] != null
            ? DateTime.parse(row['last_seen_at'] as String).toUtc()
            : null,
      );
}

/// One active emoji reaction per participant per message.
class MessageReaction {
  const MessageReaction({
    required this.messageId,
    required this.privateSpaceId,
    required this.deviceId,
    required this.emoji,
    required this.createdAt,
  });

  final String messageId;
  final String privateSpaceId;
  final String deviceId;
  final String emoji;
  final DateTime createdAt;

  static MessageReaction fromRow(Map<String, dynamic> row) => MessageReaction(
        messageId: row['message_id'] as String,
        privateSpaceId: row['private_space_id'] as String,
        deviceId: row['device_id'] as String,
        emoji: row['emoji'] as String,
        createdAt: row['created_at'] != null
            ? DateTime.parse(row['created_at'] as String).toUtc()
            : DateTime.now().toUtc(),
      );
}

enum PeerActivity {
  offline,
  online,
  typing,
  recordingVoice,
}
