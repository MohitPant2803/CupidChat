import 'package:cupidchat/core/models/chat_message.dart';
import 'package:cupidchat/core/storage/local_chat_db.dart';
import 'package:cupidchat/core/storage/user_preferences_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('offline queue returns only own pending/failed text messages in chronological order', () async {
    final cache = InMemoryChatCacheStore();
    final t1 = DateTime.utc(2026, 12, 25, 10, 0);
    final t2 = DateTime.utc(2026, 12, 25, 10, 1);
    final t3 = DateTime.utc(2026, 12, 25, 10, 2);

    await cache.upsertMessage(
      ChatMessage(
        clientMsgId: 'c-later',
        privateSpaceId: 's1',
        senderDeviceId: 'me',
        type: MessageType.text,
        body: const {'text': 'second'},
        createdAt: t2,
        deliveryStatus: DeliveryStatus.failed,
      ),
    );
    await cache.upsertMessage(
      ChatMessage(
        clientMsgId: 'c-first',
        privateSpaceId: 's1',
        senderDeviceId: 'me',
        type: MessageType.text,
        body: const {'text': 'first'},
        createdAt: t1,
        deliveryStatus: DeliveryStatus.sending,
      ),
    );
    await cache.upsertMessage(
      ChatMessage(
        id: 'srv-ok',
        clientMsgId: 'c-sent',
        privateSpaceId: 's1',
        senderDeviceId: 'me',
        type: MessageType.text,
        body: const {'text': 'already sent'},
        createdAt: t3,
        deliveryStatus: DeliveryStatus.sent,
      ),
    );
    await cache.upsertMessage(
      ChatMessage(
        clientMsgId: 'c-peer',
        privateSpaceId: 's1',
        senderDeviceId: 'peer',
        type: MessageType.text,
        body: const {'text': 'from peer'},
        createdAt: t1,
        deliveryStatus: DeliveryStatus.failed,
      ),
    );

    final pending = await cache.getPendingOutgoing(
      privateSpaceId: 's1',
      senderDeviceId: 'me',
    );
    expect(pending.map((m) => m.clientMsgId).toList(), ['c-first', 'c-later']);
  });

  test('CupidPreferences JSON serialization round-trips all fields cleanly', () {
    const prefs = CupidPreferences(
      displayLabel: 'Mohit Phone',
      pushEnabled: false,
      soundEnabled: false,
      sendReadReceipts: false,
      showOnlineStatus: true,
      autoDownloadMedia: false,
    );
    final restored = CupidPreferences.fromJson(prefs.toJson());
    expect(restored.displayLabel, 'Mohit Phone');
    expect(restored.pushEnabled, isFalse);
    expect(restored.soundEnabled, isFalse);
    expect(restored.sendReadReceipts, isFalse);
    expect(restored.showOnlineStatus, isTrue);
    expect(restored.autoDownloadMedia, isFalse);
  });
}
