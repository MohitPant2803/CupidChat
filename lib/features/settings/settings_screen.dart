import 'package:flutter/material.dart';

import '../../addons/addon_registry.dart';
import '../../config/app_config.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/chat/chat_repository.dart';
import '../../core/storage/user_preferences_service.dart';
import 'device_management_screen.dart';
import 'safety_verification_screen.dart';

/// Complete Settings & Privacy screen (Phase 7).
/// Every toggle persists locally and syncs to Supabase `user_preferences`.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.auth,
    required this.repo,
  });

  final AuthController auth;
  final ChatRepository repo;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late CupidPreferences _prefs;
  bool _clearingCache = false;

  @override
  void initState() {
    super.initState();
    _prefs = widget.repo.preferencesService.prefs;
  }

  Future<void> _update(CupidPreferences next) async {
    setState(() => _prefs = next);
    await widget.repo.savePreferencesAndSync(next);
  }

  Future<void> _editDisplayLabel() async {
    final controller = TextEditingController(text: _prefs.displayLabel);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Device display name'),
        content: TextField(
          controller: controller,
          maxLength: 64,
          decoration: const InputDecoration(hintText: 'e.g. Mohit’s phone'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (updated == null || updated.isEmpty) return;
    await _update(_prefs.copyWith(displayLabel: updated));
  }

  Future<void> _clearMediaCache() async {
    setState(() => _clearingCache = true);
    try {
      await widget.repo.mediaService.clearMediaCache();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Local media cache cleared. Saved gallery photos and server copies are untouched.',
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not clear media cache.')),
      );
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final addonItems = AddonRegistry.instance.settingsItems;
    final scheme = Theme.of(context).colorScheme;
    final retentionLabel = AppConfig.mediaExpiryHours == 0
        ? 'Permanent (no auto-expiry)'
        : '${AppConfig.mediaExpiryHours} hours';

    return Scaffold(
      appBar: AppBar(title: const Text('Settings & privacy')),
      body: SafeArea(
        child: ListView(
          children: [
            _sectionHeader(context, 'Profile & connection'),
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: const Text('Device display name'),
              subtitle: Text(_prefs.displayLabel),
              onTap: _editDisplayLabel,
            ),
            ListTile(
              leading: Icon(
                widget.repo.isConnected ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                color: widget.repo.isConnected ? scheme.primary : scheme.error,
              ),
              title: Text(widget.repo.isConnected ? 'Connected' : 'Offline'),
              subtitle: Text(
                widget.repo.peer != null
                    ? 'Partner slot active (${widget.repo.peer!.deviceLabel})'
                    : 'Waiting for partner device',
              ),
            ),
            const Divider(),
            _sectionHeader(context, 'Notifications'),
            SwitchListTile(
              secondary: const Icon(Icons.notifications_outlined),
              title: const Text('Push notifications'),
              subtitle: const Text('Privacy-safe alerts ("New message" only, no preview text).'),
              value: _prefs.pushEnabled,
              onChanged: (v) => _update(_prefs.copyWith(pushEnabled: v)),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.volume_up_outlined),
              title: const Text('Notification sound'),
              value: _prefs.soundEnabled,
              onChanged: _prefs.pushEnabled
                  ? (v) => _update(_prefs.copyWith(soundEnabled: v))
                  : null,
            ),
            const Divider(),
            _sectionHeader(context, 'Privacy'),
            SwitchListTile(
              secondary: const Icon(Icons.done_all_rounded),
              title: const Text('Read receipts'),
              subtitle: const Text('Send read confirmations when you open the chat.'),
              value: _prefs.sendReadReceipts,
              onChanged: (v) => _update(_prefs.copyWith(sendReadReceipts: v)),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.visibility_outlined),
              title: const Text('Online & last-seen status'),
              subtitle: const Text('Share your online presence with your partner.'),
              value: _prefs.showOnlineStatus,
              onChanged: (v) => _update(_prefs.copyWith(showOnlineStatus: v)),
            ),
            const Divider(),
            _sectionHeader(context, 'Media & storage'),
            SwitchListTile(
              secondary: const Icon(Icons.downloading_outlined),
              title: const Text('Auto-download media'),
              subtitle: const Text('Photos/videos are only cached privately, never auto-saved to gallery.'),
              value: _prefs.autoDownloadMedia,
              onChanged: (v) => _update(_prefs.copyWith(autoDownloadMedia: v)),
            ),
            ListTile(
              leading: const Icon(Icons.history_toggle_off_rounded),
              title: const Text('Photo & video retention'),
              subtitle: Text(retentionLabel),
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('Clear local media cache'),
              subtitle: const Text('Frees phone storage without deleting saved gallery items.'),
              trailing: _clearingCache
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _clearingCache ? null : _clearMediaCache,
            ),
            const Divider(),
            _sectionHeader(context, 'Security'),
            ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: const Text('Encryption & safety code'),
              subtitle: const Text('Compare X25519 fingerprints with your partner.'),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SafetyVerificationScreen(
                      localE2eePubB64: widget.repo.localE2eePubB64,
                      peer: widget.repo.peer,
                      deviceSecurityLevel: widget.auth.deviceSecurityLevel,
                    ),
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.manage_accounts_outlined),
              title: const Text('Device & recovery management'),
              subtitle: const Text('Regenerate recovery code, approve joint recovery, or disconnect.'),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => DeviceManagementScreen(auth: widget.auth),
                  ),
                );
              },
            ),
            if (addonItems.isNotEmpty) ...[
              const Divider(),
              _sectionHeader(context, 'Personal add-ons'),
              ...addonItems.map(
                (item) => ListTile(
                  leading: Icon(item.icon),
                  title: Text(item.label),
                  onTap: () => item.onTap(context),
                ),
              ),
            ],
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(BuildContext context, String label) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
        ),
      );
}
