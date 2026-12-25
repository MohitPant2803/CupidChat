import 'package:flutter/material.dart';

import '../../core/api/cupid_api_client.dart';
import '../../core/auth/auth_controller.dart';
import 'waiting_for_partner_screen.dart';
import 'widgets/recovery_code_card.dart';

class CreateSpaceScreen extends StatefulWidget {
  const CreateSpaceScreen({super.key, required this.auth});

  final AuthController auth;

  @override
  State<CreateSpaceScreen> createState() => _CreateSpaceScreenState();
}

class _CreateSpaceScreenState extends State<CreateSpaceScreen> {
  final _labelController = TextEditingController(text: 'Owner Android phone');
  bool _loading = false;
  String? _error;
  CreateSpaceResult? _created;

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.auth.createPrivateSpace(
        deviceLabel: _labelController.text.trim(),
      );
      if (!mounted) return;
      setState(() => _created = result);
    } on CupidApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Could not create private space. Please try again.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final created = _created;

    return Scaffold(
      appBar: AppBar(title: const Text('Create our private space')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: created == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'This device will generate a hardware-backed identity key and create '
                      'your private space for exactly two people.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _labelController,
                      maxLength: 64,
                      decoration: const InputDecoration(
                        labelText: 'Device label',
                        hintText: 'e.g. Mohit’s phone',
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
                      onPressed: _loading ? null : _create,
                      child: _loading
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Create space & generate codes'),
                    ),
                  ],
                )
              : RecoveryCodeCard(
                  recoveryCode: created.recoveryCode,
                  confirmButtonLabel: 'Show partner invitation code',
                  onConfirmed: () {
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute(
                        builder: (_) => WaitingForPartnerScreen(
                          auth: widget.auth,
                          invitationCode: created.invitationCode,
                          expiresAt: created.invitationExpiresAt,
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}
