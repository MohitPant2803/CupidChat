import 'package:flutter/material.dart';

import '../../core/crypto/e2ee_key_service.dart';
import '../../core/models/chat_message.dart';

/// Displays the symmetric safety fingerprint derived from both devices'
/// X25519 public keys so the couple can verify there is no MITM attack.
class SafetyVerificationScreen extends StatefulWidget {
  const SafetyVerificationScreen({
    super.key,
    required this.localE2eePubB64,
    required this.peer,
    required this.deviceSecurityLevel,
  });

  final String? localE2eePubB64;
  final PeerDeviceInfo? peer;
  final String? deviceSecurityLevel;

  @override
  State<SafetyVerificationScreen> createState() => _SafetyVerificationScreenState();
}

class _SafetyVerificationScreenState extends State<SafetyVerificationScreen> {
  String? _fingerprint;

  @override
  void initState() {
    super.initState();
    _compute();
  }

  Future<void> _compute() async {
    final local = widget.localE2eePubB64;
    final peerKey = widget.peer?.e2eePublicKey;
    if (local == null || peerKey == null) return;
    final fp = await E2eeKeyService.computeSafetyFingerprint(local, peerKey);
    if (mounted) setState(() => _fingerprint = fp);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Privacy code')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Icon(Icons.verified_user_rounded, size: 52, color: scheme.primary),
            const SizedBox(height: 16),
            Text(
              'Compare this code with your partner',
              textAlign: TextAlign.center,
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              'If both phones show the exact same code, your chat is private '
              'between just the two of you.',
              textAlign: TextAlign.center,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Text(
                _fingerprint ??
                    (widget.peer == null
                        ? 'Partner not connected yet'
                        : 'Calculating...'),
                textAlign: TextAlign.center,
                style: text.headlineSmall?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (widget.peer != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.favorite_outline_rounded),
                title: Text('Connected with ${widget.peer!.deviceLabel}'),
                subtitle: Text(
                  widget.peer!.isActive ? 'Connected' : 'Disconnected',
                ),
              ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'Messages and media are end-to-end encrypted between your two phones. '
                'Please note that no app can stop screenshots or photos taken of a screen.',
                style: text.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
