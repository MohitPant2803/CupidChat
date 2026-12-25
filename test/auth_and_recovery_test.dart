import 'package:cupidchat/core/auth/auth_controller.dart';
import 'package:cupidchat/core/crypto/device_identity_service.dart';
import 'package:cupidchat/core/crypto/e2ee_key_service.dart';
import 'package:cupidchat/core/storage/secure_session_store.dart';
import 'package:cupidchat/features/setup/widgets/recovery_code_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _InMemorySecretStore implements KeyValueSecretStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

class _FakeIdentityService implements DeviceIdentityService {
  bool exists = false;
  int generateCalls = 0;

  @override
  Future<void> deleteIdentity() async => exists = false;

  @override
  Future<DevicePublicIdentity> generateIdentity({bool overwrite = false}) async {
    generateCalls++;
    exists = true;
    return const DevicePublicIdentity(
      publicKeySpkiBase64: 'FAKE_SPKI',
      hardwareBacked: true,
      securityLevel: 'tee',
    );
  }

  @override
  Future<DevicePublicIdentity?> getPublicIdentity() async => exists
      ? const DevicePublicIdentity(
          publicKeySpkiBase64: 'FAKE_SPKI',
          hardwareBacked: true,
          securityLevel: 'tee',
        )
      : null;

  @override
  Future<bool> hasIdentity() async => exists;

  @override
  Future<String> signPayload(String payload) async => 'FAKE_SIG';
}

void main() {
  test('never silently creates new identity when Keystore key is missing', () async {
    final mem = _InMemorySecretStore();
    final store = SecureSessionStore(store: mem);
    final identity = _FakeIdentityService()..exists = false;

    await store.saveSession(
      StoredSession(
        privateSpaceId: 'space-1',
        deviceId: 'dev-1',
        participantSlot: 'owner',
        authEpoch: 1,
        sessionToken: 'tok',
        sessionExpiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
      ),
    );

    final auth = AuthController(
      identityService: identity,
      e2eeKeyService: E2eeKeyService(storage: mem),
      sessionStore: store,
    );
    await auth.initialize();

    expect(auth.bootState, AppBootState.lostIdentity);
    expect(identity.generateCalls, 0);
  });

  test('Option-A encrypted key bundle round-trips and rejects wrong code', () async {
    final mem1 = _InMemorySecretStore();
    final e2ee1 = E2eeKeyService(storage: mem1);
    final originalPub = await e2ee1.generateKeyPair();
    const recoveryCode = 'RC-ABCD-EFGH-JKLM-NPQR-STVW-XYZ0-1234-5678';

    final bundle = await e2ee1.createEncryptedKeyBundle(recoveryCode);

    final mem2 = _InMemorySecretStore();
    final e2ee2 = E2eeKeyService(storage: mem2);
    // Formatting tolerance (lowercase, spaces)
    final restoredPub = await e2ee2.restoreEncryptedKeyBundle(
      rawRecoveryCode: recoveryCode.toLowerCase().replaceAll('-', ' '),
      encryptedBundleJson: bundle,
    );
    expect(restoredPub, originalPub);

    final mem3 = _InMemorySecretStore();
    final e2ee3 = E2eeKeyService(storage: mem3);
    expect(
      () => e2ee3.restoreEncryptedKeyBundle(
        rawRecoveryCode: 'RC-0000-0000-0000-0000-0000-0000-0000-0000',
        encryptedBundleJson: bundle,
      ),
      throwsA(anything),
    );
  });

  test('safety fingerprint is symmetric across both participants', () async {
    final fp1 = await E2eeKeyService.computeSafetyFingerprint('PUB_A', 'PUB_B');
    final fp2 = await E2eeKeyService.computeSafetyFingerprint('PUB_B', 'PUB_A');
    expect(fp1, fp2);
    expect(fp1.length, 19); // XXXX-XXXX-XXXX-XXXX
  });

  testWidgets('RecoveryCodeCard blocks Continue until user confirms saving', (tester) async {
    var confirmed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RecoveryCodeCard(
              recoveryCode: 'RC-TEST-CODE-1234',
              onConfirmed: () => confirmed = true,
            ),
          ),
        ),
      ),
    );

    final btn = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(btn.onPressed, isNull);

    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();

    final enabledBtn = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(enabledBtn.onPressed, isNotNull);

    await tester.tap(find.byType(FilledButton));
    expect(confirmed, isTrue);
  });
}
