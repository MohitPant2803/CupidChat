import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api/cupid_api_client.dart';
import '../../core/auth/auth_controller.dart';
import '../setup/welcome_screen.dart';
import '../setup/widgets/recovery_code_card.dart';

class DeviceManagementScreen extends StatefulWidget {
  const DeviceManagementScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  State<DeviceManagementScreen> createState() => _DeviceManagementScreenState();
}

class _DeviceManagementScreenState extends State<DeviceManagementScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _regenerateRecovery() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final newCode = await widget.auth.regenerateRecoveryCode();
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        builder: (ctx) => Padding(
          padding: EdgeInsets.only(
            left: 24,
            right: 24,
            top: 24,
            bottom: 24 + MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            child: RecoveryCodeCard(
              recoveryCode: newCode,
              confirmButtonLabel: 'Done',
              onConfirmed: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      );
    } on CupidApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Failed to regenerate recovery code.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _issueJointRecovery() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await widget.auth.approveJointRecoveryForPartner();
      final code = res['invitationCode'] as String;
      final targetSlot = res['targetSlot'] as String;
      final expiresAt = res['expiresAt'] as String;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Joint recovery code created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Share this short-lived single-use code with your partner to restore '
                'the "$targetSlot" slot. Their old device will be revoked once claimed.',
              ),
              const SizedBox(height: 12),
              SelectableText(
                code,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text('Expires UTC: ${expiresAt.substring(0, 16).replaceFirst('T', ' ')}'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Code copied.')),
                );
              },
              child: const Text('Copy'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } on CupidApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Failed to create joint recovery code.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect & lock private space?'),
        content: const Text(
          'This revokes this device immediately and locks the space so no third party '
          'can join. Re-entry will require your private recovery code or joint recovery.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Disconnect & lock'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.auth.disconnectAndLockSpace();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => WelcomeScreen(auth: widget.auth)),
        (_) => false,
      );
    } on CupidApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not disconnect right now.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.auth.session;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Device & recovery')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.smartphone_rounded),
                title: Text('Authorized slot: ${session?.participantSlot ?? '-'}'),
                subtitle: Text(
                  'Keystore: ${widget.auth.deviceSecurityLevel ?? 'unknown'} • '
                  'Epoch: ${session?.authEpoch ?? '-'}',
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            ],
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.key_rounded),
              title: const Text('Regenerate recovery code'),
              subtitle: const Text('Invalidates your previous code and generates a new one.'),
              onTap: _busy ? null : _regenerateRecovery,
            ),
            ListTile(
              leading: const Icon(Icons.handshake_rounded),
              title: const Text('Approve partner joint recovery'),
              subtitle: const Text(
                'Generate a short-lived code if your partner lost both phone and recovery code.',
              ),
              onTap: _busy ? null : _issueJointRecovery,
            ),
            const Divider(height: 32),
            ListTile(
              leading: Icon(Icons.lock_outline_rounded, color: scheme.error),
              title: Text(
                'Disconnect & lock private space',
                style: TextStyle(color: scheme.error),
              ),
              subtitle: const Text('Revokes this device and prevents any third party from joining.'),
              onTap: _busy ? null : _disconnect,
            ),
          ],
        ),
      ),
    );
  }
}
