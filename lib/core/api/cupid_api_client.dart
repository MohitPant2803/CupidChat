import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../config/app_config.dart';

class CupidApiException implements Exception {
  const CupidApiException({
    required this.code,
    required this.message,
    required this.statusCode,
  });

  final String code;
  final String message;
  final int statusCode;

  @override
  String toString() => 'CupidApiException($statusCode, $code): $message';
}

/// Thin HTTP client for CupidChat Supabase Edge Functions.
/// Never logs request/response bodies because pairing & recovery responses
/// carry one-time invitation codes, recovery codes, and device tokens.
class CupidApiClient {
  CupidApiClient({http.Client? httpClient, String? baseUrl})
      : _http = httpClient ?? http.Client(),
        _baseUrl = (baseUrl ?? AppConfig.edgeFunctionsBaseUrl).replaceAll(RegExp(r'/+$'), '');

  final http.Client _http;
  final String _baseUrl;

  Future<Map<String, dynamic>> post(
    String functionName,
    Map<String, dynamic> body, {
    String? bearerToken,
  }) async {
    if (_baseUrl.isEmpty || _baseUrl.contains('YOUR_PROJECT_REF')) {
      throw const CupidApiException(
        code: 'BACKEND_NOT_CONFIGURED',
        message: 'Supabase backend URL is not configured yet.',
        statusCode: 0,
      );
    }

    final uri = Uri.parse('$_baseUrl/$functionName');
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'apikey': AppConfig.supabaseAnonKey,
      if (bearerToken != null && bearerToken.isNotEmpty)
        'Authorization': 'Bearer $bearerToken',
    };

    http.Response response;
    try {
      response = await _http
          .post(uri, headers: headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 25));
    } catch (_) {
      throw const CupidApiException(
        code: 'NETWORK_ERROR',
        message: 'Unable to reach server. Check your internet connection.',
        statusCode: 0,
      );
    }

    Map<String, dynamic> decoded = {};
    try {
      decoded = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      // Fall through to generic error handling.
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final errObj = decoded['error'] as Map<String, dynamic>?;
      throw CupidApiException(
        code: (errObj?['code'] as String?) ?? 'REQUEST_FAILED',
        message: (errObj?['message'] as String?) ?? 'Request failed (${response.statusCode}).',
        statusCode: response.statusCode,
      );
    }

    return decoded;
  }

  Future<Map<String, dynamic>> createSpace({
    required String publicKey,
    required String e2eePublicKey,
    required String deviceLabel,
  }) =>
      post('create-space', {
        'publicKey': publicKey,
        'e2eePublicKey': e2eePublicKey,
        'deviceLabel': deviceLabel,
      });

  Future<Map<String, dynamic>> pairWithInvite({
    required String invitationCode,
    required String publicKey,
    required String e2eePublicKey,
    required String deviceLabel,
  }) =>
      post('pair-with-invite', {
        'invitationCode': invitationCode,
        'publicKey': publicKey,
        'e2eePublicKey': e2eePublicKey,
        'deviceLabel': deviceLabel,
      });

  Future<String> requestChallenge({
    required String purpose,
    String? deviceId,
  }) async {
    final res = await post('auth-challenge', {
      'purpose': purpose,
      if (deviceId != null) 'deviceId': deviceId,
    });
    return res['nonce'] as String;
  }

  Future<Map<String, dynamic>> exchangeChallengeForSession({
    required String deviceId,
    required String nonce,
    required String signature,
  }) =>
      post('auth-session', {
        'deviceId': deviceId,
        'nonce': nonce,
        'signature': signature,
      });

  Future<Map<String, dynamic>> recoverDevice({
    required String recoveryCode,
    required String nonce,
    required String signature,
    required String publicKey,
    required String e2eePublicKey,
    required String deviceLabel,
  }) =>
      post('recover-device', {
        'recoveryCode': recoveryCode,
        'nonce': nonce,
        'signature': signature,
        'publicKey': publicKey,
        'e2eePublicKey': e2eePublicKey,
        'deviceLabel': deviceLabel,
      });

  Future<void> saveKeyBundle({
    required String deviceId,
    required String nonce,
    required String signature,
    required String encryptedKeyBundle,
  }) async {
    await post('save-key-bundle', {
      'deviceId': deviceId,
      'nonce': nonce,
      'signature': signature,
      'encryptedKeyBundle': encryptedKeyBundle,
    });
  }

  Future<String> regenerateRecovery({
    required String deviceId,
    required String nonce,
    required String signature,
    String? encryptedKeyBundle,
  }) async {
    final res = await post('regenerate-recovery', {
      'deviceId': deviceId,
      'nonce': nonce,
      'signature': signature,
      if (encryptedKeyBundle != null) 'encryptedKeyBundle': encryptedKeyBundle,
    });
    return res['recoveryCode'] as String;
  }

  Future<Map<String, dynamic>> createJointRecoveryInvite({
    required String deviceId,
    required String nonce,
    required String signature,
  }) =>
      post('joint-recovery-invite', {
        'deviceId': deviceId,
        'nonce': nonce,
        'signature': signature,
      });

  Future<void> disconnectDevice({
    required String deviceId,
    required String nonce,
    required String signature,
    bool lockSpace = true,
  }) async {
    await post('disconnect-device', {
      'deviceId': deviceId,
      'nonce': nonce,
      'signature': signature,
      'lockSpace': lockSpace,
    });
  }
}
