import 'package:flutter/material.dart';

import '../../core/api/cupid_api_client.dart';
import '../../core/auth/auth_controller.dart';
import '../chat/conversation_shell_screen.dart';
import 'widgets/recovery_code_card.dart';

class JoinSpaceScreen extends StatefulWidget {
  const JoinSpaceScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  State<JoinSpaceScreen> createState() => _JoinSpaceScreenState();
}

class _JoinSpaceScreenState extends State<JoinSpaceScreen> {
  final _inviteController = TextEditingController();
  final _labelController = TextEditingController(text: 'Partner Android phone');
  bool _loading = false;
  String? _error;
  PairResult? _paired;

  @override
  void dispose() {
    _inviteController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    final code = _inviteController.text.trim();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the invitation code shared by your partner.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.auth.joinWithInvitation(
        invitationCode: code,
        deviceLabel: _labelController.text.trim(),
      );
      if (!mounted) return;
      setState(() => _paired = result);
    } on CupidApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Could not join space. Please verify the code and try again.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paired = _paired;

    return Scaffold(
      appBar: AppBar(title: const Text('Join our private space')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: paired == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Enter the single-use invitation code generated on your partner’s phone. '
                      'Recovery codes cannot be used here.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _inviteController,
                      textCapitalization: TextCapitalization.characters,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Invitation code',
                        hintText: 'XXXX-XXXX-XXXX-XXXX',
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _labelController,
                      maxLength: 64,
                      decoration: const InputDecoration(
                        labelText: 'Device label',
                        hintText: 'e.g. Partner’s phone',
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _loading ? null : _join,
                      child: _loading
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Connect to private space'),
                    ),
                  ],
                )
              : RecoveryCodeCard(
                  recoveryCode: paired.recoveryCode,
                  confirmButtonLabel: 'Enter our private space',
                  onConfirmed: () {
                    Navigator.of(context).pushAndRemoveUntil(
                      MaterialPageRoute(
                        builder: (_) => ConversationShellScreen(auth: widget.auth),
                      ),
                      (_) => false,
                    );
                  },
                ),
        ),
      ),
    );
  }
}
