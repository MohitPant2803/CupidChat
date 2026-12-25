import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Encrypted JSON envelope stored in `messages.encrypted_payload`.
///
/// The server only sees opaque ciphertext, nonce, salt, and non-secret routing
/// metadata (`v`, `alg`, `senderPub`, `peerPub`) required so both authorized
/// devices (and a recovered device with Option-A key backup) can derive the
/// identical per-message AES-256-GCM key.
class EncryptedEnvelope {
  const EncryptedEnvelope({
    required this.version,
    required this.algorithm,
    required this.senderE2eePubB64,
    required this.peerE2eePubB64,
    required this.saltB64,
    required this.nonceB64,
    required this.ciphertextB64,
    required this.macB64,
  });

  final int version;
  final String algorithm;
  final String senderE2eePubB64;
  final String peerE2eePubB64;
  final String saltB64;
  final String nonceB64;
  final String ciphertextB64;
  final String macB64;

  Map<String, dynamic> toJson() => {
        'v': version,
        'alg': algorithm,
        'senderPub': senderE2eePubB64,
        'peerPub': peerE2eePubB64,
        'salt': saltB64,
        'nonce': nonceB64,
        'ct': ciphertextB64,
        'mac': macB64,
      };

  static EncryptedEnvelope fromJson(Map<String, dynamic> json) => EncryptedEnvelope(
        version: (json['v'] as num).toInt(),
        algorithm: json['alg'] as String,
        senderE2eePubB64: json['senderPub'] as String,
        peerE2eePubB64: json['peerPub'] as String,
        saltB64: json['salt'] as String,
        nonceB64: json['nonce'] as String,
        ciphertextB64: json['ct'] as String,
        macB64: json['mac'] as String,
      );
}

/// Encrypted media blob metadata + random symmetric file key (travels inside E2EE message payload).
class EncryptedMediaKey {
  const EncryptedMediaKey({
    required this.fileKeyB64,
    required this.nonceB64,
    required this.macB64,
    required this.sha256B64,
  });

  final String fileKeyB64;
  final String nonceB64;
  final String macB64;
  final String sha256B64;

  Map<String, dynamic> toJson() => {
        'k': fileKeyB64,
        'n': nonceB64,
        'm': macB64,
        'h': sha256B64,
      };

  static EncryptedMediaKey fromJson(Map<String, dynamic> json) => EncryptedMediaKey(
        fileKeyB64: json['k'] as String,
        nonceB64: json['n'] as String,
        macB64: json['m'] as String,
        sha256B64: json['h'] as String,
      );
}

/// End-to-end encryption helper using established primitives only:
///   - X25519 key agreement
///   - HKDF-SHA256 with unique 32-byte per-message random salt
///   - AES-256-GCM authenticated encryption with AAD binding
///     (`privateSpaceId | clientMsgId | messageType | version`)
///
/// NOTE: Does not yet implement a Signal Double Ratchet (no per-message DH
/// ratcheting / post-compromise security). Documented honestly in Phase 3.
class MessageCipher {
  MessageCipher();

  static const int currentVersion = 1;
  static const String algorithmName = 'X25519+HKDF-SHA256+AES-256-GCM';

  final X25519 _x25519 = X25519();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Sha256 _sha256 = Sha256();

  Uint8List _randomBytes(int length) {
    final rng = Random.secure();
    return Uint8List.fromList(List.generate(length, (_) => rng.nextInt(256)));
  }

  List<int> _buildAad({
    required String privateSpaceId,
    required String clientMsgId,
    required String messageType,
    required int version,
  }) =>
      utf8.encode('cupidchat:aad:v$version|$privateSpaceId|$clientMsgId|$messageType');

  Future<SecretKey> _deriveMessageKey({
    required SimpleKeyPair localKeyPair,
    required String remotePubB64,
    required List<int> salt,
    required String privateSpaceId,
    required String clientMsgId,
  }) async {
    final remotePub = SimplePublicKey(base64Decode(remotePubB64), type: KeyPairType.x25519);
    final shared = await _x25519.sharedSecretKey(
      keyPair: localKeyPair,
      remotePublicKey: remotePub,
    );
    return _hkdf.deriveKey(
      secretKey: shared,
      nonce: salt,
      info: utf8.encode('cupidchat:msg:v1|$privateSpaceId|$clientMsgId'),
    );
  }

  /// Encrypts a JSON message body before it leaves the sender's device.
  Future<EncryptedEnvelope> encryptMessage({
    required SimpleKeyPair localKeyPair,
    required String localPubB64,
    required String peerPubB64,
    required String privateSpaceId,
    required String clientMsgId,
    required String messageType,
    required Map<String, dynamic> body,
  }) async {
    final salt = _randomBytes(32);
    final msgKey = await _deriveMessageKey(
      localKeyPair: localKeyPair,
      remotePubB64: peerPubB64,
      salt: salt,
      privateSpaceId: privateSpaceId,
      clientMsgId: clientMsgId,
    );
    final aad = _buildAad(
      privateSpaceId: privateSpaceId,
      clientMsgId: clientMsgId,
      messageType: messageType,
      version: currentVersion,
    );
    final plaintext = utf8.encode(jsonEncode(body));
    final box = await _aesGcm.encrypt(plaintext, secretKey: msgKey, aad: aad);

    return EncryptedEnvelope(
      version: currentVersion,
      algorithm: algorithmName,
      senderE2eePubB64: localPubB64,
      peerE2eePubB64: peerPubB64,
      saltB64: base64Encode(salt),
      nonceB64: base64Encode(box.nonce),
      ciphertextB64: base64Encode(box.cipherText),
      macB64: base64Encode(box.mac.bytes),
    );
  }

  /// Decrypts an envelope on either participant's authorized device.
  /// Throws [SecretBoxAuthenticationError] if ciphertext, nonce, or AAD was tampered with.
  Future<Map<String, dynamic>> decryptMessage({
    required SimpleKeyPair localKeyPair,
    required String localPubB64,
    required EncryptedEnvelope envelope,
    required String privateSpaceId,
    required String clientMsgId,
    required String messageType,
  }) async {
    if (envelope.version != currentVersion) {
      throw UnsupportedError('Unsupported encryption envelope version: ${envelope.version}');
    }

    // Choose the counterpart's public key regardless of whether we sent or received it.
    final remotePubB64 = envelope.senderE2eePubB64 == localPubB64
        ? envelope.peerE2eePubB64
        : envelope.senderE2eePubB64;

    final salt = base64Decode(envelope.saltB64);
    final msgKey = await _deriveMessageKey(
      localKeyPair: localKeyPair,
      remotePubB64: remotePubB64,
      salt: salt,
      privateSpaceId: privateSpaceId,
      clientMsgId: clientMsgId,
    );
    final aad = _buildAad(
      privateSpaceId: privateSpaceId,
      clientMsgId: clientMsgId,
      messageType: messageType,
      version: envelope.version,
    );
    final box = SecretBox(
      base64Decode(envelope.ciphertextB64),
      nonce: base64Decode(envelope.nonceB64),
      mac: Mac(base64Decode(envelope.macB64)),
    );
    final clear = await _aesGcm.decrypt(box, secretKey: msgKey, aad: aad);
    return jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
  }

  /// Encrypts raw media bytes with a fresh random 256-bit key before upload.
  Future<({Uint8List ciphertext, EncryptedMediaKey key})> encryptMediaBytes(
    Uint8List plainBytes,
  ) async {
    final fileKeyBytes = _randomBytes(32);
    final secretKey = SecretKey(fileKeyBytes);
    final box = await _aesGcm.encrypt(plainBytes, secretKey: secretKey);
    final ciphertext = Uint8List.fromList(box.cipherText);
    final digest = await _sha256.hash(ciphertext);

    return (
      ciphertext: ciphertext,
      key: EncryptedMediaKey(
        fileKeyB64: base64Encode(fileKeyBytes),
        nonceB64: base64Encode(box.nonce),
        macB64: base64Encode(box.mac.bytes),
        sha256B64: base64Encode(digest.bytes),
      ),
    );
  }

  /// Verifies SHA-256 integrity and decrypts media bytes downloaded from private Storage.
  Future<Uint8List> decryptMediaBytes({
    required Uint8List ciphertext,
    required EncryptedMediaKey key,
  }) async {
    final digest = await _sha256.hash(ciphertext);
    final actualHash = base64Encode(digest.bytes);
    if (actualHash != key.sha256B64) {
      throw const FormatException('Encrypted media integrity check failed.');
    }
    final box = SecretBox(
      ciphertext,
      nonce: base64Decode(key.nonceB64),
      mac: Mac(base64Decode(key.macB64)),
    );
    final clear = await _aesGcm.decrypt(box, secretKey: SecretKey(base64Decode(key.fileKeyB64)));
    return Uint8List.fromList(clear);
  }
}
