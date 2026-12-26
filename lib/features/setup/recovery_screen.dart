import 'package:flutter/material.dart';

import '../../core/api/cupid_api_client.dart';
import '../../core/auth/auth_controller.dart';
import '../chat/conversation_screen.dart';

class RecoveryScreen extends StatefulWidget {
  const RecoveryScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  final _codeController = TextEditingController();
  final _labelController = TextEditingController(text: 'My new phone');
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
      setState(() => _error = 'Enter your recovery code.');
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
          title: const Text('Welcome back'),
          content: Text(
            'This phone is now connected and your old phone has been signed out.\n\n'
            'Partner: ${result.peerConnected ? 'Connected' : 'Not connected right now'}.\n'
            'Past messages: ${result.historyKeyRestored ? 'Restored' : 'New messages only'}.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Open chat'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => ConversationScreen(auth: widget.auth)),
        (_) => false,
      );
    } on CupidApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Could not restore access. Please check your code and try again.');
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
                  'This connects your new phone and signs out your old one. '
                  'Old phone drafts may not carry over.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _codeController,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Recovery code',
                  hintText: 'RC-XXXX-XXXX-...',
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _labelController,
                maxLength: 64,
                decoration: const InputDecoration(
                  labelText: 'Your name',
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
                    : const Text('Restore access'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
