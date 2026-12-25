/// Centralized compile-time configuration for CupidChat.
///
/// Values are supplied via `--dart-define-from-file=config/app_secrets.json`
/// (which is gitignored) so public forks can drop in their own backend config.
/// NEVER place service-role keys, peppers, or JWT secrets here.
class AppConfig {
  const AppConfig._();

  static const String appName = String.fromEnvironment(
    'appName',
    defaultValue: 'CupidChat',
  );

  static const String packageId = 'com.cupidchat.app';

  static const String supabaseUrl = String.fromEnvironment(
    'supabaseUrl',
    defaultValue: '',
  );

  static const String supabaseAnonKey = String.fromEnvironment(
    'supabaseAnonKey',
    defaultValue: '',
  );

  static const String edgeFunctionsBaseUrl = String.fromEnvironment(
    'edgeFunctionsBaseUrl',
    defaultValue: '',
  );

  static const int invitationExpiryHours = int.fromEnvironment(
    'invitationExpiryHours',
    defaultValue: 24,
  );

  static const int mediaExpiryHours = int.fromEnvironment(
    'mediaExpiryHours',
    defaultValue: 48,
  );

  static const int voiceNoteRetentionDays = int.fromEnvironment(
    'voiceNoteRetentionDays',
    defaultValue: 30,
  );

  static const bool enablePrivateAddons = bool.fromEnvironment(
    'enablePrivateAddons',
    defaultValue: false,
  );

  static bool get isBackendConfigured =>
      supabaseUrl.isNotEmpty &&
      supabaseAnonKey.isNotEmpty &&
      edgeFunctionsBaseUrl.isNotEmpty &&
      !supabaseUrl.contains('YOUR_PROJECT_REF');
}
