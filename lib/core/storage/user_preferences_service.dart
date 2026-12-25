import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CupidPreferences {
  const CupidPreferences({
    this.displayLabel = 'Android phone',
    this.pushEnabled = true,
    this.soundEnabled = true,
    this.sendReadReceipts = true,
    this.showOnlineStatus = true,
    this.autoDownloadMedia = true,
  });

  final String displayLabel;
  final bool pushEnabled;
  final bool soundEnabled;
  final bool sendReadReceipts;
  final bool showOnlineStatus;
  final bool autoDownloadMedia;

  CupidPreferences copyWith({
    String? displayLabel,
    bool? pushEnabled,
    bool? soundEnabled,
    bool? sendReadReceipts,
    bool? showOnlineStatus,
    bool? autoDownloadMedia,
  }) =>
      CupidPreferences(
        displayLabel: displayLabel ?? this.displayLabel,
        pushEnabled: pushEnabled ?? this.pushEnabled,
        soundEnabled: soundEnabled ?? this.soundEnabled,
        sendReadReceipts: sendReadReceipts ?? this.sendReadReceipts,
        showOnlineStatus: showOnlineStatus ?? this.showOnlineStatus,
        autoDownloadMedia: autoDownloadMedia ?? this.autoDownloadMedia,
      );

  Map<String, dynamic> toNotificationJson() => {
        'pushEnabled': pushEnabled,
        'soundEnabled': soundEnabled,
      };

  Map<String, dynamic> toPrivacyJson() => {
        'sendReadReceipts': sendReadReceipts,
        'showOnlineStatus': showOnlineStatus,
      };

  Map<String, dynamic> toMediaJson() => {
        'autoDownloadMedia': autoDownloadMedia,
      };

  Map<String, dynamic> toJson() => {
        'displayLabel': displayLabel,
        ...toNotificationJson(),
        ...toPrivacyJson(),
        ...toMediaJson(),
      };

  static CupidPreferences fromJson(Map<String, dynamic> json) => CupidPreferences(
        displayLabel: (json['displayLabel'] as String?) ?? 'Android phone',
        pushEnabled: (json['pushEnabled'] as bool?) ?? true,
        soundEnabled: (json['soundEnabled'] as bool?) ?? true,
        sendReadReceipts: (json['sendReadReceipts'] as bool?) ?? true,
        showOnlineStatus: (json['showOnlineStatus'] as bool?) ?? true,
        autoDownloadMedia: (json['autoDownloadMedia'] as bool?) ?? true,
      );
}

class UserPreferencesService extends ChangeNotifier {
  UserPreferencesService();

  static const String _storageKey = 'cupid_user_preferences_v1';

  CupidPreferences _prefs = const CupidPreferences();
  bool _loaded = false;

  CupidPreferences get prefs => _prefs;
  bool get isLoaded => _loaded;

  Future<CupidPreferences> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        _prefs = CupidPreferences.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {
      // Keep safe defaults if local storage is unavailable.
    }
    _loaded = true;
    notifyListeners();
    return _prefs;
  }

  Future<void> update(CupidPreferences next) async {
    _prefs = next;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_storageKey, jsonEncode(next.toJson()));
    } catch (_) {
      // Non-fatal.
    }
  }
}
