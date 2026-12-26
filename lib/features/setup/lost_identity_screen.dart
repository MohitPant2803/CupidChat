import 'package:flutter/material.dart';

import '../../core/auth/auth_controller.dart';
import 'join_space_screen.dart';
import 'recovery_screen.dart';

/// Shown when prior pairing metadata exists but the Android Keystore identity
/// key is missing (e.g. app data cleared or key store invalidated).
/// Never silently generates a replacement identity.
class LostIdentityScreen extends StatelessWidget {
  const LostIdentityScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Reconnect your phone')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              Icon(Icons.shield_outlined, size: 56, color: scheme.error),
              const SizedBox(height: 16),
              Text(
                'Your phone needs to reconnect',
                textAlign: TextAlign.center,
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              Text(
                'App data on this phone was cleared or reset. To keep your chat '
                'private, enter your recovery code or ask your partner for a '
                'reconnect code.',
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const Spacer(),
              FilledButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => RecoveryScreen(auth: auth)),
                  );
                },
                child: const Text('Use my recovery code'),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => JoinSpaceScreen(auth: auth)),
                  );
                },
                child: const Text('Use partner’s reconnect code'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
