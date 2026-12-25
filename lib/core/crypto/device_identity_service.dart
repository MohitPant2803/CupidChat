import 'package:flutter/services.dart';

/// Platform-agnostic interface for the device's asymmetric signing identity.
///
/// Android uses Android Keystore (StrongBox -> TEE -> software Keystore EC P-256).
/// Future iOS support can implement this interface with Secure Enclave.
abstract class DeviceIdentityService {
  /// Returns true if a signing keypair already exists for this installation.
  Future<bool> hasIdentity();

  /// Generates a fresh ECDSA P-256 keypair inside hardware-backed storage.
  /// Throws if a key already exists unless [overwrite] is explicitly true.
  Future<DevicePublicIdentity> generateIdentity({bool overwrite = false});

  /// Reads the current public key SPKI (base64) without exposing private key material.
  Future<DevicePublicIdentity?> getPublicIdentity();

  /// Signs UTF-8 [payload] with ECDSA P-256 / SHA-256 inside the Keystore.
  /// Returns base64-encoded ASN.1 DER signature.
  Future<String> signPayload(String payload);

  /// Deletes the local Keystore signing key (used only on explicit disconnect/reset).
  Future<void> deleteIdentity();
}

class DevicePublicIdentity {
  const DevicePublicIdentity({
    required this.publicKeySpkiBase64,
    required this.hardwareBacked,
    required this.securityLevel,
  });

  final String publicKeySpkiBase64;
  final bool hardwareBacked;

  /// e.g. 'strongbox', 'tee', 'software', or 'unknown'.
  final String securityLevel;
}

class AndroidKeystoreIdentityService implements DeviceIdentityService {
  AndroidKeystoreIdentityService({
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'com.cupidchat.app/device_keystore';

  final MethodChannel _channel;

  @override
  Future<bool> hasIdentity() async {
    final result = await _channel.invokeMethod<bool>('hasIdentity');
    return result ?? false;
  }

  @override
  Future<DevicePublicIdentity> generateIdentity({bool overwrite = false}) async {
    final map = await _channel.invokeMapMethod<String, dynamic>(
      'generateIdentity',
      {'overwrite': overwrite},
    );
    if (map == null || map['publicKeySpkiBase64'] == null) {
      throw StateError('Device Keystore did not return a public key.');
    }
    return DevicePublicIdentity(
      publicKeySpkiBase64: map['publicKeySpkiBase64'] as String,
      hardwareBacked: (map['hardwareBacked'] as bool?) ?? false,
      securityLevel: (map['securityLevel'] as String?) ?? 'unknown',
    );
  }

  @override
  Future<DevicePublicIdentity?> getPublicIdentity() async {
    final map = await _channel.invokeMapMethod<String, dynamic>('getPublicIdentity');
    if (map == null || map['publicKeySpkiBase64'] == null) return null;
    return DevicePublicIdentity(
      publicKeySpkiBase64: map['publicKeySpkiBase64'] as String,
      hardwareBacked: (map['hardwareBacked'] as bool?) ?? false,
      securityLevel: (map['securityLevel'] as String?) ?? 'unknown',
    );
  }

  @override
  Future<String> signPayload(String payload) async {
    final sig = await _channel.invokeMethod<String>(
      'signPayload',
      {'payload': payload},
    );
    if (sig == null || sig.isEmpty) {
      throw StateError('Device Keystore returned an empty signature.');
    }
    return sig;
  }

  @override
  Future<void> deleteIdentity() async {
    await _channel.invokeMethod<void>('deleteIdentity');
  }
}
