import 'package:flutter/foundation.dart';

import '../api/cupid_api_client.dart';
import '../crypto/device_identity_service.dart';
import '../crypto/e2ee_key_service.dart';
import '../storage/secure_session_store.dart';

enum AppBootState {
  loading,
  unpaired,
  lostIdentity,
  awaitingPartner,
  paired,
}

class CreateSpaceResult {
  const CreateSpaceResult({
    required this.invitationCode,
    required this.invitationExpiresAt,
    required this.recoveryCode,
  });

  final String invitationCode;
  final DateTime invitationExpiresAt;
  final String recoveryCode;
}

class PairResult {
  const PairResult({
    required this.recoveryCode,
    required this.peerConnected,
  });

  final String recoveryCode;
  final bool peerConnected;
}

class RecoveryResult {
  const RecoveryResult({
    required this.peerConnected,
    required this.historyKeyRestored,
    required this.notice,
  });

  final bool peerConnected;
  final bool historyKeyRestored;
  final String notice;
}

/// Coordinates device identity lifecycle, pairing, challenge-response JWT
/// refresh, lost-identity detection, recovery, and disconnect.
class AuthController extends ChangeNotifier {
  AuthController({
    DeviceIdentityService? identityService,
    E2eeKeyService? e2eeKeyService,
    SecureSessionStore? sessionStore,
    CupidApiClient? apiClient,
  })  : _identity = identityService ?? AndroidKeystoreIdentityService(),
        _e2ee = e2eeKeyService ?? E2eeKeyService(),
        _store = sessionStore ?? SecureSessionStore(),
        _api = apiClient ?? CupidApiClient();

  final DeviceIdentityService _identity;
  final E2eeKeyService _e2ee;
  final SecureSessionStore _store;
  final CupidApiClient _api;

  AppBootState _bootState = AppBootState.loading;
  StoredSession? _session;
  String? _deviceSecurityLevel;
  Future<String>? _refreshInFlight;

  AppBootState get bootState => _bootState;
  StoredSession? get session => _session;
  String? get deviceSecurityLevel => _deviceSecurityLevel;

  Future<void> initialize() async {
    _bootState = AppBootState.loading;
    notifyListeners();

    final stored = await _store.readSession();
    final everPaired = await _store.hasEverPaired();
    final hasKey = await _safeHasIdentity();

    // Critical security requirement:
    // NEVER silently create a new identity when Keystore data disappeared.
    if ((stored != null || everPaired) && !hasKey) {
      _session = stored;
      _bootState = AppBootState.lostIdentity;
      notifyListeners();
      return;
    }

    if (stored == null) {
      _bootState = AppBootState.unpaired;
      notifyListeners();
      return;
    }

    _session = stored;
    final pub = await _identity.getPublicIdentity();
    _deviceSecurityLevel = pub?.securityLevel;

    if (stored.pendingInvitationCode != null) {
      _bootState = AppBootState.awaitingPartner;
    } else {
      _bootState = AppBootState.paired;
    }
    notifyListeners();
  }

  Future<bool> _safeHasIdentity() async {
    try {
      return await _identity.hasIdentity();
    } catch (_) {
      return false;
    }
  }

  Future<CreateSpaceResult> createPrivateSpace({required String deviceLabel}) async {
    final signingId = await _identity.generateIdentity(overwrite: true);
    final e2eePubB64 = await _e2ee.generateKeyPair();
    _deviceSecurityLevel = signingId.securityLevel;

    final res = await _api.createSpace(
      publicKey: signingId.publicKeySpkiBase64,
      e2eePublicKey: e2eePubB64,
      deviceLabel: deviceLabel,
    );

    final recoveryCode = res['recoveryCode'] as String;
    final inviteCode = res['invitationCode'] as String;
    final inviteExpiresAt = DateTime.parse(res['invitationExpiresAt'] as String).toUtc();

    final newSession = StoredSession(
      privateSpaceId: res['privateSpaceId'] as String,
      deviceId: res['deviceId'] as String,
      participantSlot: res['participantSlot'] as String,
      authEpoch: (res['authEpoch'] as num).toInt(),
      sessionToken: res['sessionToken'] as String,
      sessionExpiresAt: DateTime.parse(res['sessionExpiresAt'] as String).toUtc(),
      pendingInvitationCode: inviteCode,
      pendingInvitationExpiresAt: inviteExpiresAt,
    );
    await _store.saveSession(newSession);
    _session = newSession;

    // Best-effort Option-A encrypted key backup immediately after space creation.
    await _uploadEncryptedKeyBundle(deviceId: newSession.deviceId, rawRecoveryCode: recoveryCode);

    _bootState = AppBootState.awaitingPartner;
    notifyListeners();
    return CreateSpaceResult(
      invitationCode: inviteCode,
      invitationExpiresAt: inviteExpiresAt,
      recoveryCode: recoveryCode,
    );
  }

  Future<PairResult> joinWithInvitation({
    required String invitationCode,
    required String deviceLabel,
  }) async {
    final signingId = await _identity.generateIdentity(overwrite: true);
    final e2eePubB64 = await _e2ee.generateKeyPair();
    _deviceSecurityLevel = signingId.securityLevel;

    final res = await _api.pairWithInvite(
      invitationCode: invitationCode,
      publicKey: signingId.publicKeySpkiBase64,
      e2eePublicKey: e2eePubB64,
      deviceLabel: deviceLabel,
    );

    final recoveryCode = res['recoveryCode'] as String;
    final newSession = StoredSession(
      privateSpaceId: res['privateSpaceId'] as String,
      deviceId: res['deviceId'] as String,
      participantSlot: res['participantSlot'] as String,
      authEpoch: (res['authEpoch'] as num).toInt(),
      sessionToken: res['sessionToken'] as String,
      sessionExpiresAt: DateTime.parse(res['sessionExpiresAt'] as String).toUtc(),
    );
    await _store.saveSession(newSession);
    _session = newSession;

    await _uploadEncryptedKeyBundle(deviceId: newSession.deviceId, rawRecoveryCode: recoveryCode);

    _bootState = AppBootState.paired;
    notifyListeners();
    return PairResult(
      recoveryCode: recoveryCode,
      peerConnected: (res['peerConnected'] as bool?) ?? false,
    );
  }

  Future<RecoveryResult> restoreWithRecoveryCode({
    required String recoveryCode,
    required String deviceLabel,
  }) async {
    final signingId = await _identity.generateIdentity(overwrite: true);
    final e2eePubB64 = await _e2ee.generateKeyPair();
    _deviceSecurityLevel = signingId.securityLevel;

    final nonce = await _api.requestChallenge(purpose: 'recovery');
    final proofPayload = 'cupidchat:recovery:v1:$nonce:$e2eePubB64';
    final sig = await _identity.signPayload(proofPayload);

    final res = await _api.recoverDevice(
      recoveryCode: recoveryCode,
      nonce: nonce,
      signature: sig,
      publicKey: signingId.publicKeySpkiBase64,
      e2eePublicKey: e2eePubB64,
      deviceLabel: deviceLabel,
    );

    // Attempt Option-A key bundle restoration (allows reading server-side history).
    var keyRestored = false;
    final bundle = res['encryptedKeyBundle'] as String?;
    if (bundle != null && bundle.isNotEmpty) {
      try {
        await _e2ee.restoreEncryptedKeyBundle(
          rawRecoveryCode: recoveryCode,
          encryptedBundleJson: bundle,
        );
        keyRestored = true;
      } catch (_) {
        // Keep new E2EE keypair if bundle cannot be decrypted.
        keyRestored = false;
      }
    }

    final newSession = StoredSession(
      privateSpaceId: res['privateSpaceId'] as String,
      deviceId: res['deviceId'] as String,
      participantSlot: res['participantSlot'] as String,
      authEpoch: (res['authEpoch'] as num).toInt(),
      sessionToken: res['sessionToken'] as String,
      sessionExpiresAt: DateTime.parse(res['sessionExpiresAt'] as String).toUtc(),
    );
    await _store.saveSession(newSession);
    _session = newSession;
    _bootState = AppBootState.paired;
    notifyListeners();

    return RecoveryResult(
      peerConnected: (res['peerConnected'] as bool?) ?? false,
      historyKeyRestored: keyRestored,
      notice: (res['notice'] as String?) ??
          'Your old phone has been signed out. Drafts saved only on that phone may not carry over.',
    );
  }

  Future<void> markPartnerJoined() async {
    final current = _session;
    if (current == null) return;
    final updated = current.copyWith(clearPendingInvite: true);
    await _store.saveSession(updated);
    _session = updated;
    _bootState = AppBootState.paired;
    notifyListeners();
  }

  Future<String> ensureValidSessionToken() async {
    final current = _session;
    if (current == null) throw StateError('Device is not paired.');
    if (current.isTokenValid) return current.sessionToken!;

    // Single-flight guard: prevents concurrent PostgREST + Realtime requests
    // from burning each other's challenge-response nonces.
    final existing = _refreshInFlight;
    if (existing != null) return existing;

    final future = _refreshSessionToken(current);
    _refreshInFlight = future;
    try {
      return await future;
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<String> _refreshSessionToken(StoredSession current) async {
    final nonce = await _api.requestChallenge(
      purpose: 'device_auth',
      deviceId: current.deviceId,
    );
    final payload = 'cupidchat:device_auth:v1:${current.deviceId}:$nonce';
    final sig = await _identity.signPayload(payload);
    final res = await _api.exchangeChallengeForSession(
      deviceId: current.deviceId,
      nonce: nonce,
      signature: sig,
    );
    final refreshed = current.copyWith(
      sessionToken: res['sessionToken'] as String,
      sessionExpiresAt: DateTime.parse(res['sessionExpiresAt'] as String).toUtc(),
      authEpoch: (res['authEpoch'] as num).toInt(),
    );
    await _store.saveSession(refreshed);
    _session = refreshed;
    notifyListeners();
    return refreshed.sessionToken!;
  }

  Future<String> regenerateRecoveryCode() async {
    final current = _session;
    if (current == null) throw StateError('Device is not paired.');
    final nonce = await _api.requestChallenge(
      purpose: 'device_auth',
      deviceId: current.deviceId,
    );
    final payload = 'cupidchat:regenerate_recovery:v1:${current.deviceId}:$nonce';
    final sig = await _identity.signPayload(payload);
    final newCode = await _api.regenerateRecovery(
      deviceId: current.deviceId,
      nonce: nonce,
      signature: sig,
    );
    await _uploadEncryptedKeyBundle(deviceId: current.deviceId, rawRecoveryCode: newCode);
    return newCode;
  }

  Future<Map<String, dynamic>> approveJointRecoveryForPartner() async {
    final current = _session;
    if (current == null) throw StateError('Device is not paired.');
    final nonce = await _api.requestChallenge(
      purpose: 'joint_recovery_approve',
      deviceId: current.deviceId,
    );
    final payload = 'cupidchat:joint_recovery_approve:v1:${current.deviceId}:$nonce';
    final sig = await _identity.signPayload(payload);
    return _api.createJointRecoveryInvite(
      deviceId: current.deviceId,
      nonce: nonce,
      signature: sig,
    );
  }

  Future<void> disconnectAndLockSpace() async {
    final current = _session;
    if (current == null) return;
    final nonce = await _api.requestChallenge(
      purpose: 'device_auth',
      deviceId: current.deviceId,
    );
    final payload = 'cupidchat:disconnect:v1:${current.deviceId}:$nonce';
    final sig = await _identity.signPayload(payload);
    await _api.disconnectDevice(
      deviceId: current.deviceId,
      nonce: nonce,
      signature: sig,
      lockSpace: true,
    );
    await _identity.deleteIdentity();
    await _e2ee.deleteKeyPair();
    await _store.clearSession(resetPairedFlag: true);
    _session = null;
    _bootState = AppBootState.unpaired;
    notifyListeners();
  }

  Future<void> _uploadEncryptedKeyBundle({
    required String deviceId,
    required String rawRecoveryCode,
  }) async {
    try {
      final bundle = await _e2ee.createEncryptedKeyBundle(rawRecoveryCode);
      final nonce = await _api.requestChallenge(purpose: 'device_auth', deviceId: deviceId);
      final payload = 'cupidchat:save_key_bundle:v1:$deviceId:$nonce';
      final sig = await _identity.signPayload(payload);
      await _api.saveKeyBundle(
        deviceId: deviceId,
        nonce: nonce,
        signature: sig,
        encryptedKeyBundle: bundle,
      );
    } catch (_) {
      // Non-fatal: user can still re-backup from Device Management.
    }
  }
}
