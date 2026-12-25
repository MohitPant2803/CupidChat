import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Displays a one-time private recovery code with copy support and a mandatory
/// confirmation checkbox before the user can continue.
class RecoveryCodeCard extends StatefulWidget {
  const RecoveryCodeCard({
    super.key,
    required this.recoveryCode,
    required this.onConfirmed,
    this.confirmButtonLabel = 'Continue',
  });

  final String recoveryCode;
  final VoidCallback onConfirmed;
  final String confirmButtonLabel;

  @override
  State<RecoveryCodeCard> createState() => _RecoveryCodeCardState();
}

class _RecoveryCodeCardState extends State<RecoveryCodeCard> {
  bool _savedChecked = false;
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.recoveryCode));
    if (!mounted) return;
    setState(() => _copied = true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Recovery code copied. Store it somewhere private.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Your Private Recovery Code',
                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              SelectableText(
                widget.recoveryCode,
                style: text.titleMedium?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 1.1,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _copy,
                icon: Icon(_copied ? Icons.check : Icons.copy_rounded),
                label: Text(_copied ? 'Copied' : 'Copy recovery code'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            'This code is shown only once and is never stored in plain text on the server. '
            'If you lose this phone, you will need this code to restore access and revoke the old device. '
            'Locally cached data on an old device may not be recoverable.',
            style: text.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
          ),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _savedChecked,
          onChanged: (v) => setState(() => _savedChecked = v ?? false),
          title: const Text('I have saved this recovery code in a safe, private place.'),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _savedChecked ? widget.onConfirmed : null,
          child: Text(widget.confirmButtonLabel),
        ),
      ],
    );
  }
}
