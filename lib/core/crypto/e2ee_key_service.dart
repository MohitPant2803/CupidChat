import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../storage/secure_session_store.dart';

/// Manages the device's X25519 end-to-end encryption keypair and the Option-A
/// client-side encrypted key backup derived from the user's recovery code.
///
/// Domain separation guarantees:
/// - Server recovery verifier uses PBKDF2-SHA256 + server pepper (`recovery:v1:`)
/// - Client key-backup encryption key uses HKDF-SHA256 (`cupidchat:key-backup:v1`)
///   so the backend NEVER possesses the key needed to decrypt the key bundle.
class E2eeKeyService {
  E2eeKeyService({KeyValueSecretStore? storage})
      : _storage = storage ?? FlutterKeyValueSecretStore();

  static const String _privateKeyStorageKey = 'cupid_e2ee_x25519_priv_b64';
  static const String _publicKeyStorageKey = 'cupid_e2ee_x25519_pub_b64';
  static const int _backupSaltBytes = 16;

  final KeyValueSecretStore _storage;
  final X25519 _x25519 = X25519();
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  Future<bool> hasKeyPair() async {
    final priv = await _storage.read(_privateKeyStorageKey);
    return priv != null && priv.isNotEmpty;
  }

  /// Generates and securely persists a new X25519 keypair; returns base64 public key.
  Future<String> generateKeyPair() async {
    final pair = await _x25519.newKeyPair();
    final privBytes = await pair.extractPrivateKeyBytes();
    final pubKey = await pair.extractPublicKey();
    final pubB64 = base64Encode(pubKey.bytes);
    await _storage.write(_privateKeyStorageKey, base64Encode(privBytes));
    await _storage.write(_publicKeyStorageKey, pubB64);
    return pubB64;
  }

  Future<String?> getPublicKeyBase64() => _storage.read(_publicKeyStorageKey);

  Future<SimpleKeyPair?> loadKeyPair() async {
    final privB64 = await _storage.read(_privateKeyStorageKey);
    final pubB64 = await _storage.read(_publicKeyStorageKey);
    if (privB64 == null || pubB64 == null) return null;
    return SimpleKeyPairData(
      base64Decode(privB64),
      publicKey: SimplePublicKey(base64Decode(pubB64), type: KeyPairType.x25519),
      type: KeyPairType.x25519,
    );
  }

  Future<void> importKeyPairBytes(List<int> privateBytes, List<int> publicBytes) async {
    await _storage.write(_privateKeyStorageKey, base64Encode(privateBytes));
    await _storage.write(_publicKeyStorageKey, base64Encode(publicBytes));
  }

  Future<void> deleteKeyPair() async {
    await _storage.delete(_privateKeyStorageKey);
    await _storage.delete(_publicKeyStorageKey);
  }

  /// Normalize recovery code identically to the server (`RC-XXXX-...` or `RC XXXX ...` -> 32 chars).
  static String normalizeRecoveryCode(String raw) {
    final compact = raw.trim().toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
    final withoutPrefix = compact.startsWith('RC') && compact.length == 34
        ? compact.substring(2)
        : compact;
    return withoutPrefix
        .replaceAll('O', '0')
        .replaceAll(RegExp(r'[IL]'), '1');
  }

  Future<SecretKey> _deriveBackupKey(String rawRecoveryCode, List<int> salt) async {
    final normalized = normalizeRecoveryCode(rawRecoveryCode);
    final ikm = SecretKey(utf8.encode(normalized));
    return _hkdf.deriveKey(
      secretKey: ikm,
      nonce: salt,
      info: utf8.encode('cupidchat:key-backup:v1'),
    );
  }

  /// Option-A backup: encrypts the local X25519 keypair under a key derived
  /// client-side from [rawRecoveryCode] using HKDF-SHA256 + AES-256-GCM.
  Future<String> createEncryptedKeyBundle(String rawRecoveryCode) async {
    final privB64 = await _storage.read(_privateKeyStorageKey);
    final pubB64 = await _storage.read(_publicKeyStorageKey);
    if (privB64 == null || pubB64 == null) {
      throw StateError('No local E2EE keypair exists to back up.');
    }

    final rng = Random.secure();
    final salt = Uint8List.fromList(List.generate(_backupSaltBytes, (_) => rng.nextInt(256)));
    final key = await _deriveBackupKey(rawRecoveryCode, salt);
    final plaintext = utf8.encode(jsonEncode({'v': 1, 'priv': privB64, 'pub': pubB64}));
    final box = await _aesGcm.encrypt(plaintext, secretKey: key);

    return jsonEncode({
      'v': 1,
      'alg': 'HKDF-SHA256+AES-256-GCM',
      'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    });
  }

  /// Restores the X25519 keypair from an Option-A encrypted bundle on a replacement phone.
  Future<String> restoreEncryptedKeyBundle({
    required String rawRecoveryCode,
    required String encryptedBundleJson,
  }) async {
    final decoded = jsonDecode(encryptedBundleJson) as Map<String, dynamic>;
    final salt = base64Decode(decoded['salt'] as String);
    final nonce = base64Decode(decoded['nonce'] as String);
    final ct = base64Decode(decoded['ct'] as String);
    final mac = base64Decode(decoded['mac'] as String);

    final key = await _deriveBackupKey(rawRecoveryCode, salt);
    final clear = await _aesGcm.decrypt(
      SecretBox(ct, nonce: nonce, mac: Mac(mac)),
      secretKey: key,
    );
    final payload = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    final privB64 = payload['priv'] as String;
    final pubB64 = payload['pub'] as String;
    await importKeyPairBytes(base64Decode(privB64), base64Decode(pubB64));
    return pubB64;
  }

  /// Human-readable 16-char safety fingerprint derived from both devices' E2EE keys.
  static Future<String> computeSafetyFingerprint(String keyA, String keyB) async {
    final sorted = [keyA.trim(), keyB.trim()]..sort();
    final hash = await Sha256().hash(utf8.encode('${sorted[0]}|${sorted[1]}'));
    final hex = hash.bytes.take(8).map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
    return '${hex.substring(0, 4)}-${hex.substring(4, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}';
  }
}
