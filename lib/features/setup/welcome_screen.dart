import 'package:flutter/material.dart';

import '../../addons/addon_registry.dart';
import '../../config/app_config.dart';
import '../../core/auth/auth_controller.dart';
import 'create_space_screen.dart';
import 'join_space_screen.dart';
import 'recovery_screen.dart';

/// Initial setup screen for CupidChat.
/// No email, phone number, username, password, or public registration.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final welcomeBadges = AddonRegistry.instance.welcomeBadgeBuilders;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!AppConfig.isBackendConfigured)
                Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'Backend config missing. Fill config/app_secrets.json and run with '
                    '--dart-define-from-file=config/app_secrets.json.',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              const Spacer(),
              Icon(
                Icons.favorite_rounded,
                size: 56,
                color: colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                AppConfig.appName,
                textAlign: TextAlign.center,
                style: textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'One private space. Two people. Two authorized devices.',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              if (welcomeBadges.isNotEmpty) ...[
                const SizedBox(height: 16),
                ...welcomeBadges.map((builder) => builder(context)),
              ],
              const Spacer(),
              FilledButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => CreateSpaceScreen(auth: auth)),
                  );
                },
                child: const Text('Create our private space'),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => JoinSpaceScreen(auth: auth)),
                  );
                },
                child: const Text('Join our private space'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => RecoveryScreen(auth: auth)),
                  );
                },
                child: const Text('Restore my access'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
