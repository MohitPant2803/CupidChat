import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../config/app_config.dart';
import '../../core/auth/auth_controller.dart';
import '../chat/conversation_screen.dart';

class WaitingForPartnerScreen extends StatefulWidget {
  const WaitingForPartnerScreen({
    super.key,
    required this.auth,
    required this.invitationCode,
    required this.expiresAt,
  });

  final AuthController auth;
  final String invitationCode;
  final DateTime expiresAt;

  @override
  State<WaitingForPartnerScreen> createState() => _WaitingForPartnerScreenState();
}

class _WaitingForPartnerScreenState extends State<WaitingForPartnerScreen> {
  Timer? _pollTimer;
  bool _checking = false;
  bool _copied = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _pollTimer = Timer.periodic(const Duration(seconds: 6), (_) => _checkPartnerJoined());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.invitationCode));
    if (!mounted) return;
    setState(() => _copied = true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Invitation code copied. Share it privately with your partner.')),
    );
  }

  Future<void> _checkPartnerJoined() async {
    if (_checking || !AppConfig.isBackendConfigured) return;
    final session = widget.auth.session;
    if (session == null) return;

    setState(() => _checking = true);
    try {
      final token = await widget.auth.ensureValidSessionToken();
      final client = SupabaseClient(
        AppConfig.supabaseUrl,
        AppConfig.supabaseAnonKey,
        headers: {'Authorization': 'Bearer $token'},
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      try {
        final row = await client
            .from('private_spaces')
            .select('status')
            .eq('id', session.privateSpaceId)
            .maybeSingle();
        if (row != null && row['status'] == 'paired') {
          _pollTimer?.cancel();
          await widget.auth.markPartnerJoined();
          if (!mounted) return;
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => ConversationScreen(auth: widget.auth)),
            (_) => false,
          );
        } else if (mounted) {
          setState(() => _statusMessage = 'Still waiting for your partner to enter the code...');
        }
      } finally {
        await client.dispose();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _statusMessage = 'Checking connection — will retry automatically.');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Waiting for partner')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              Icon(Icons.hourglass_top_rounded, size: 48, color: scheme.primary),
              const SizedBox(height: 16),
              Text(
                'Share this one-time code with your partner',
                textAlign: TextAlign.center,
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Column(
                  children: [
                    SelectableText(
                      widget.invitationCode,
                      textAlign: TextAlign.center,
                      style: text.headlineSmall?.copyWith(
                        fontFamily: 'monospace',
                        letterSpacing: 1.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      () {
                        final local = widget.expiresAt.toLocal();
                        final hh = local.hour.toString().padLeft(2, '0');
                        final mm = local.minute.toString().padLeft(2, '0');
                        final d = local.day.toString().padLeft(2, '0');
                        final mo = local.month.toString().padLeft(2, '0');
                        return 'Expires $d/$mo at $hh:$mm';
                      }(),
                      style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _copyCode,
                icon: Icon(_copied ? Icons.check : Icons.copy_rounded),
                label: Text(_copied ? 'Copied' : 'Copy invitation code'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _checking ? null : _checkPartnerJoined,
                icon: _checking
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                label: const Text('Check if partner joined'),
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _statusMessage!,
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              const Spacer(),
              Text(
                'Once your partner joins, this code stops working and nobody else can enter.',
                textAlign: TextAlign.center,
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
