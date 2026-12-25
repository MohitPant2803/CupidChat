import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cupidchat/core/crypto/message_cipher.dart';
import 'package:cupidchat/core/models/chat_message.dart';
import 'package:cupidchat/core/storage/local_chat_db.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final cipher = MessageCipher();
  final x25519 = X25519();

  test('E2EE message encrypts on sender, decrypts on both devices, rejects tampering', () async {
    final alicePair = await x25519.newKeyPair();
    final bobPair = await x25519.newKeyPair();
    final evePair = await x25519.newKeyPair();

    final alicePub = base64Encode((await alicePair.extractPublicKey()).bytes);
    final bobPub = base64Encode((await bobPair.extractPublicKey()).bytes);
    final evePub = base64Encode((await evePair.extractPublicKey()).bytes);

    final envelope = await cipher.encryptMessage(
      localKeyPair: alicePair,
      localPubB64: alicePub,
      peerPubB64: bobPub,
      privateSpaceId: 'space-1',
      clientMsgId: 'msg-1',
      messageType: 'text',
      body: {'text': 'Secret hello'},
    );

    // Bob decrypts
    final bobClear = await cipher.decryptMessage(
      localKeyPair: bobPair,
      localPubB64: bobPub,
      envelope: envelope,
      privateSpaceId: 'space-1',
      clientMsgId: 'msg-1',
      messageType: 'text',
    );
    expect(bobClear['text'], 'Secret hello');

    // Alice decrypts her own sent message (needed after recovery / sync)
    final aliceClear = await cipher.decryptMessage(
      localKeyPair: alicePair,
      localPubB64: alicePub,
      envelope: envelope,
      privateSpaceId: 'space-1',
      clientMsgId: 'msg-1',
      messageType: 'text',
    );
    expect(aliceClear['text'], 'Secret hello');

    // Third device (Eve) cannot decrypt
    expect(
      () => cipher.decryptMessage(
        localKeyPair: evePair,
        localPubB64: evePub,
        envelope: envelope,
        privateSpaceId: 'space-1',
        clientMsgId: 'msg-1',
        messageType: 'text',
      ),
      throwsA(anything),
    );

    // Replay / AAD mismatch (different space ID) fails GCM authentication
    expect(
      () => cipher.decryptMessage(
        localKeyPair: bobPair,
        localPubB64: bobPub,
        envelope: envelope,
        privateSpaceId: 'space-2',
        clientMsgId: 'msg-1',
        messageType: 'text',
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );

    // Tampered clientMsgId fails GCM authentication
    expect(
      () => cipher.decryptMessage(
        localKeyPair: bobPair,
        localPubB64: bobPub,
        envelope: envelope,
        privateSpaceId: 'space-1',
        clientMsgId: 'msg-999',
        messageType: 'text',
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });

  test('encrypted media bytes round-trip and reject tampered ciphertext', () async {
    final original = Uint8List.fromList(List.generate(128, (i) => i));
    final encrypted = await cipher.encryptMediaBytes(original);
    final decrypted = await cipher.decryptMediaBytes(
      ciphertext: encrypted.ciphertext,
      key: encrypted.key,
    );
    expect(decrypted, original);

    final tampered = Uint8List.fromList(encrypted.ciphertext);
    tampered[0] ^= 0xFF;
    expect(
      () => cipher.decryptMediaBytes(ciphertext: tampered, key: encrypted.key),
      throwsA(isA<FormatException>()),
    );
  });

  test('cache deduplicates by clientMsgId and keeps receipt state monotonic', () async {
    final cache = InMemoryChatCacheStore();
    final now = DateTime.now().toUtc();

    final mSending = ChatMessage(
      clientMsgId: 'dup-1',
      privateSpaceId: 'space-1',
      senderDeviceId: 'dev-a',
      type: MessageType.text,
      body: const {'text': 'hi'},
      createdAt: now,
      deliveryStatus: DeliveryStatus.sending,
    );
    await cache.upsertMessage(mSending);

    final mSent = mSending.copyWith(id: 'srv-1', deliveryStatus: DeliveryStatus.sent);
    await cache.upsertMessage(mSent);
    await cache.updateDeliveryByServerId(
      serverMessageId: 'srv-1',
      status: DeliveryStatus.read,
    );

    // Re-sync echoing older 'sent' state must NOT downgrade 'read' back to 'sent'.
    await cache.upsertMessage(mSent);

    final all = await cache.getMessages('space-1');
    expect(all.length, 1);
    expect(all.first.id, 'srv-1');
    expect(all.first.deliveryStatus, DeliveryStatus.read);
  });
}
