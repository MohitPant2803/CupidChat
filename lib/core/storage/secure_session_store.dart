import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Persisted metadata describing this device's paired CupidChat session.
///
/// The short-lived JWT ([sessionToken]) is refreshed via challenge-response
/// authentication whenever expired.
class StoredSession {
  const StoredSession({
    required this.privateSpaceId,
    required this.deviceId,
    required this.participantSlot,
    required this.authEpoch,
    this.sessionToken,
    this.sessionExpiresAt,
    this.pendingInvitationCode,
    this.pendingInvitationExpiresAt,
  });

  final String privateSpaceId;
  final String deviceId;
  final String participantSlot;
  final int authEpoch;
  final String? sessionToken;
  final DateTime? sessionExpiresAt;
  final String? pendingInvitationCode;
  final DateTime? pendingInvitationExpiresAt;

  bool get isTokenValid =>
      sessionToken != null &&
      sessionExpiresAt != null &&
      sessionExpiresAt!.isAfter(DateTime.now().toUtc().add(const Duration(seconds: 60)));

  Map<String, dynamic> toJson() => {
        'privateSpaceId': privateSpaceId,
        'deviceId': deviceId,
        'participantSlot': participantSlot,
        'authEpoch': authEpoch,
        'sessionToken': sessionToken,
        'sessionExpiresAt': sessionExpiresAt?.toUtc().toIso8601String(),
        'pendingInvitationCode': pendingInvitationCode,
        'pendingInvitationExpiresAt': pendingInvitationExpiresAt?.toUtc().toIso8601String(),
      };

  static StoredSession fromJson(Map<String, dynamic> json) => StoredSession(
        privateSpaceId: json['privateSpaceId'] as String,
        deviceId: json['deviceId'] as String,
        participantSlot: json['participantSlot'] as String,
        authEpoch: (json['authEpoch'] as num).toInt(),
        sessionToken: json['sessionToken'] as String?,
        sessionExpiresAt: json['sessionExpiresAt'] != null
            ? DateTime.parse(json['sessionExpiresAt'] as String).toUtc()
            : null,
        pendingInvitationCode: json['pendingInvitationCode'] as String?,
        pendingInvitationExpiresAt: json['pendingInvitationExpiresAt'] != null
            ? DateTime.parse(json['pendingInvitationExpiresAt'] as String).toUtc()
            : null,
      );

  StoredSession copyWith({
    String? sessionToken,
    DateTime? sessionExpiresAt,
    int? authEpoch,
    bool clearPendingInvite = false,
  }) =>
      StoredSession(
        privateSpaceId: privateSpaceId,
        deviceId: deviceId,
        participantSlot: participantSlot,
        authEpoch: authEpoch ?? this.authEpoch,
        sessionToken: sessionToken ?? this.sessionToken,
        sessionExpiresAt: sessionExpiresAt ?? this.sessionExpiresAt,
        pendingInvitationCode: clearPendingInvite ? null : pendingInvitationCode,
        pendingInvitationExpiresAt: clearPendingInvite ? null : pendingInvitationExpiresAt,
      );
}

/// Abstract key-value wrapper so unit tests can run in memory without platform channels.
abstract class KeyValueSecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterKeyValueSecretStore implements KeyValueSecretStore {
  FlutterKeyValueSecretStore([FlutterSecureStorage? storage])
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class SecureSessionStore {
  SecureSessionStore({KeyValueSecretStore? store})
      : _store = store ?? FlutterKeyValueSecretStore();

  static const String _sessionKey = 'cupid_session_v1';
  static const String _hasEverPairedKey = 'cupid_has_ever_paired_v1';

  final KeyValueSecretStore _store;

  Future<StoredSession?> readSession() async {
    final raw = await _store.read(_sessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return StoredSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(StoredSession session) async {
    await _store.write(_sessionKey, jsonEncode(session.toJson()));
    await _store.write(_hasEverPairedKey, 'true');
  }

  Future<bool> hasEverPaired() async {
    final val = await _store.read(_hasEverPairedKey);
    return val == 'true';
  }

  /// Clears active session (disconnect/reset). Leaves no stale JWT behind.
  Future<void> clearSession({bool resetPairedFlag = false}) async {
    await _store.delete(_sessionKey);
    if (resetPairedFlag) {
      await _store.delete(_hasEverPairedKey);
    }
  }
}
