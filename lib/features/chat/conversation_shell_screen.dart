import 'package:flutter/material.dart';

import '../../addons/addon_registry.dart';
import '../../config/app_config.dart';
import '../../core/auth/auth_controller.dart';
import '../settings/device_management_screen.dart';

/// Phase 2 post-pairing shell showing verified device state and navigation to
/// Device & Recovery Management. Phase 3 replaces the body with live E2EE chat.
class ConversationShellScreen extends StatelessWidget {
  const ConversationShellScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  Widget build(BuildContext context) {
    final session = auth.session;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final headerActions = AddonRegistry.instance.headerActions;
    final headerExtras = AddonRegistry.instance.chatHeaderExtrasBuilders;

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppConfig.appName),
        actions: [
          ...headerActions.map(
            (action) => IconButton(
              tooltip: action.label,
              icon: Icon(action.icon),
              onPressed: () => action.onTap(context),
            ),
          ),
          IconButton(
            tooltip: 'Device & recovery',
            icon: const Icon(Icons.security_rounded),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DeviceManagementScreen(auth: auth),
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...headerExtras.map((b) => b(context)),
              const Spacer(),
              Icon(Icons.verified_user_rounded, size: 52, color: scheme.primary),
              const SizedBox(height: 16),
              Text(
                'Private space connected',
                textAlign: TextAlign.center,
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                'Slot: ${session?.participantSlot ?? '-'} • '
                'Epoch: ${session?.authEpoch ?? '-'} • '
                'Keystore: ${auth.deviceSecurityLevel ?? 'pending'}',
                textAlign: TextAlign.center,
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'Live end-to-end encrypted messaging arrives in Phase 3. '
                  'End-to-end encryption is not yet active on messages.',
                  textAlign: TextAlign.center,
                  style: text.bodySmall,
                ),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => DeviceManagementScreen(auth: auth),
                    ),
                  );
                },
                icon: const Icon(Icons.manage_accounts_rounded),
                label: const Text('Device & recovery management'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
