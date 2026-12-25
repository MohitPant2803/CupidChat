import 'dart:typed_data';

import 'package:cupidchat/config/app_config.dart';
import 'package:cupidchat/core/api/cupid_api_client.dart';
import 'package:cupidchat/core/crypto/message_cipher.dart';
import 'package:cupidchat/core/media/media_service.dart';
import 'package:cupidchat/core/models/chat_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('photo/video and voice-note retention default to permanent (0)', () {
    expect(AppConfig.mediaExpiryHours, 0);
    expect(AppConfig.voiceNoteRetentionDays, 0);
  });

  test('EncryptedMediaKey round-trips cleanly through JSON', () async {
    final cipher = MessageCipher();
    final sample = Uint8List.fromList([10, 20, 30, 40, 50]);
    final encrypted = await cipher.encryptMediaBytes(sample);
    final decodedKey = EncryptedMediaKey.fromJson(encrypted.key.toJson());
    final plain = await cipher.decryptMediaBytes(
      ciphertext: encrypted.ciphertext,
      key: decodedKey,
    );
    expect(plain, sample);
  });

  test('MediaService rejects empty upload before network call', () async {
    final service = MediaService();
    expect(
      () => service.encryptAndUpload(
        bearerToken: 'tok',
        messageId: 'm1',
        fileType: MessageType.photo,
        plainBytes: Uint8List(0),
      ),
      throwsA(isA<CupidApiException>()),
    );
  });
}
