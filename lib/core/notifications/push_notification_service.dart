import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../api/cupid_api_client.dart';

/// Privacy-safe notification service combining:
///   1. Local Android notifications (`flutter_local_notifications`) so incoming
///      Realtime messages alert you immediately whenever the chat isn't open —
///      even without Firebase setup.
///   2. Optional FCM HTTP v1 push trigger (`send-push`) for waking the phone
///      when the app is fully closed (activates once `google-services.json` and
///      the 3 Firebase secrets are configured).
class PushNotificationService {
  PushNotificationService({CupidApiClient? apiClient})
      : _api = apiClient ?? CupidApiClient();

  static const String _channelId = 'cupidchat_messages';
  static const String _channelName = 'Messages';
  static const int _newMessageNotificationId = 1001;

  final CupidApiClient _api;
  final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
      await _local.initialize(
        const InitializationSettings(android: androidSettings),
      );

      const channel = AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: 'New message alerts',
        importance: Importance.high,
      );
      final androidPlugin = _local
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(channel);
      await androidPlugin?.requestNotificationsPermission();
      _initialized = true;
    } catch (_) {
      // Safe no-op in unit tests / unsupported platforms.
    }
  }

  /// Shows a privacy-safe local alert ("CupidChat" / "New message") with no text preview.
  Future<void> showNewMessageAlert({
    required bool playSound,
    String title = 'CupidChat',
    String body = 'New message',
  }) async {
    try {
      if (!_initialized) await initialize();
      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: 'New message alerts',
          importance: Importance.high,
          priority: Priority.high,
          playSound: playSound,
          enableVibration: true,
        ),
      );
      await _local.show(_newMessageNotificationId, title, body, details);
    } catch (_) {
      // Best-effort; never block message delivery.
    }
  }

  Future<void> clearMessageAlerts() async {
    try {
      await _local.cancel(_newMessageNotificationId);
    } catch (_) {}
  }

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

  /// Fire-and-forget remote push trigger after an outgoing message succeeds.
  Future<void> notifyPeerNewMessage({required String bearerToken}) async {
    try {
      await _api.post('send-push', const {}, bearerToken: bearerToken);
    } catch (_) {
      // Best-effort; never blocks or fakes message send state.
    }
  }
}
