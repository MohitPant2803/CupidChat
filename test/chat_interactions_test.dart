import 'package:cupidchat/core/models/chat_message.dart';
import 'package:cupidchat/core/storage/local_chat_db.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reactions enforce one active reaction per participant per message and support removal', () async {
    final cache = InMemoryChatCacheStore();
    final now = DateTime.now().toUtc();

    // Alice reacts with heart
    await cache.upsertReaction(
      MessageReaction(
        messageId: 'm1',
        privateSpaceId: 's1',
        deviceId: 'alice',
        emoji: '❤️',
        createdAt: now,
      ),
    );
    // Bob reacts with laugh
    await cache.upsertReaction(
      MessageReaction(
        messageId: 'm1',
        privateSpaceId: 's1',
        deviceId: 'bob',
        emoji: '😂',
        createdAt: now,
      ),
    );
    // Alice changes her reaction to fire -> must replace heart, not duplicate
    await cache.upsertReaction(
      MessageReaction(
        messageId: 'm1',
        privateSpaceId: 's1',
        deviceId: 'alice',
        emoji: '🔥',
        createdAt: now,
      ),
    );

    var list = (await cache.getReactions('s1'))['m1']!;
    expect(list.length, 2);
    expect(list.firstWhere((r) => r.deviceId == 'alice').emoji, '🔥');
    expect(list.firstWhere((r) => r.deviceId == 'bob').emoji, '😂');

    // Alice removes her reaction
    await cache.removeReaction(messageId: 'm1', deviceId: 'alice');
    list = (await cache.getReactions('s1'))['m1']!;
    expect(list.length, 1);
    expect(list.first.deviceId, 'bob');
  });

  test('replyPreviewText handles deleted and expired media gracefully', () {
    final now = DateTime.now().toUtc();
    final deleted = ChatMessage(
      id: 'm-del',
      clientMsgId: 'c1',
      privateSpaceId: 's1',
      senderDeviceId: 'a',
      type: MessageType.text,
      body: const {'text': 'secret'},
      createdAt: now,
      deletedAt: now,
      deliveryStatus: DeliveryStatus.sent,
    );
    expect(deleted.replyPreviewText, 'Original message was deleted');
    expect(deleted.text, 'This message was deleted');

    final expired = ChatMessage(
      id: 'm-exp',
      clientMsgId: 'c2',
      privateSpaceId: 's1',
      senderDeviceId: 'a',
      type: MessageType.photo,
      body: const {'mediaExpired': true},
      createdAt: now,
      deliveryStatus: DeliveryStatus.sent,
    );
    expect(expired.replyPreviewText, 'Expired media');
    expect(expired.text, 'Expired media');

    final edited = ChatMessage(
      id: 'm-ed',
      clientMsgId: 'c3',
      privateSpaceId: 's1',
      senderDeviceId: 'a',
      type: MessageType.text,
      body: const {'text': 'updated'},
      createdAt: now,
      editedAt: now,
      deliveryStatus: DeliveryStatus.sent,
    );
    expect(edited.isEdited, isTrue);
    expect(edited.replyPreviewText, 'updated');
  });
}
