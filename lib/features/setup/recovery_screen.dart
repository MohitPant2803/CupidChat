import 'package:flutter/material.dart';

import '../../core/api/cupid_api_client.dart';
import '../../core/auth/auth_controller.dart';
import '../chat/conversation_shell_screen.dart';

class RecoveryScreen extends StatefulWidget {
  const RecoveryScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  final _codeController = TextEditingController();
  final _labelController = TextEditingController(text: 'Replacement Android phone');
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _codeController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() => _error = 'Enter your private recovery code (starts with RC-).');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.auth.restoreWithRecoveryCode(
        recoveryCode: code,
        deviceLabel: _labelController.text.trim(),
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Access restored'),
          content: Text(
            '${result.notice}\n\n'
            'Partner status: ${result.peerConnected ? 'Still connected' : 'Not currently active'}.\n'
            'History key backup: ${result.historyKeyRestored ? 'Restored' : 'Unavailable (new messages only)'}.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Open conversation'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => ConversationShellScreen(auth: widget.auth)),
        (_) => false,
      );
    } on CupidApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Recovery failed. Please verify the code and try again.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Restore my access')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Restoring will register this phone as your authorized device and '
                  'immediately revoke your previous phone. Locally cached data on the '
                  'old device may not be recoverable.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _codeController,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Private recovery code',
                  hintText: 'RC-XXXX-XXXX-...',
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _labelController,
                maxLength: 64,
                decoration: const InputDecoration(
                  labelText: 'Replacement device label',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: scheme.error)),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _loading ? null : _restore,
                child: _loading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Verify & restore access'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
