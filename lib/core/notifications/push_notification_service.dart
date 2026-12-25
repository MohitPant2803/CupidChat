import 'package:supabase_flutter/supabase_flutter.dart';

import '../api/cupid_api_client.dart';

/// Privacy-safe push notification coordinator.
///
/// Public/fork builds without real Firebase credentials remain 100% functional;
/// when FCM credentials are configured on Android + Supabase Edge Function
/// secrets, `send-push` delivers minimal "New message" alerts without leaking
/// message plaintext or media previews.
class PushNotificationService {
  PushNotificationService({CupidApiClient? apiClient})
      : _api = apiClient ?? CupidApiClient();

  final CupidApiClient _api;

  Future<void> registerDeviceToken({
    required SupabaseClient authedClient,
    required String deviceId,
    required String token,
    String platform = 'android',
  }) async {
    if (token.trim().isEmpty) return;
    await authedClient.from('device_tokens').upsert(
      {
        'device_id': deviceId,
        'token': token.trim(),
        'platform': platform,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      onConflict: 'device_id',
    );
  }

  /// Fire-and-forget notification trigger after an encrypted message succeeds.
  Future<void> notifyPeerNewMessage({required String bearerToken}) async {
    try {
      await _api.post('send-push', const {}, bearerToken: bearerToken);
    } catch (_) {
      // Push delivery is best-effort and never blocks or fakes message send state.
    }
  }
}
