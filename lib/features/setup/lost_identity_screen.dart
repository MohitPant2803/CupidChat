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
      appBar: AppBar(title: const Text('Device identity missing')),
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
                'We could not find this device’s secure key',
                textAlign: TextAlign.center,
                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              Text(
                'For your privacy, CupidChat never silently creates a new identity after '
                'app data is lost or reset. Use your private recovery code to restore '
                'access, or ask your still-connected partner to generate a one-time '
                'joint recovery invitation code.',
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
                child: const Text('Restore with my recovery code'),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => JoinSpaceScreen(auth: auth)),
                  );
                },
                child: const Text('Use partner’s joint recovery invite'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
