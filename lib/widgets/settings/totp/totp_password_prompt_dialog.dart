import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/settings/change_password/change_password_field.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Password re-confirmation dialog shown before starting TOTP setup (#1341).
///
/// Keys: `totp_setup_password_field`, `totp_setup_password_visibility`,
/// `totp_setup_password_error`, `totp_setup_password_cancel`, and
/// `totp_setup_password_continue`.
class TotpPasswordPromptDialog extends StatefulWidget {
  /// Creates the password confirmation dialog body.
  const TotpPasswordPromptDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Called with the entered current password.
  final ValueChanged<String> onSubmit;

  /// Called when the user cancels setup.
  final VoidCallback onCancel;

  /// Whether the setup request is in flight.
  final bool isWorking;

  /// Inline error copy from the last attempt, or null.
  final String? error;

  @override
  State<TotpPasswordPromptDialog> createState() =>
      _TotpPasswordPromptDialogState();
}

class _TotpPasswordPromptDialogState extends State<TotpPasswordPromptDialog> {
  final _passwordController = TextEditingController();

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !widget.isWorking && _passwordController.text.isNotEmpty;

  void _submit() {
    if (_canSubmit) widget.onSubmit(_passwordController.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return QuarkWidget.alertDialog(
      title: const Text('Set up two-factor authentication'),
      scrollable: true,
      content: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter your current password to generate a setup code for your '
              'authenticator app.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            ChangePasswordField(
              keyPrefix: 'totp_setup_password',
              label: 'Current password',
              controller: _passwordController,
              autofillHints: const [AutofillHints.password],
              enabled: !widget.isWorking,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            if (widget.error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                widget.error!,
                key: const ValueKey('totp_setup_password_error'),
                style: TextStyle(color: tokens.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('totp_setup_password_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('totp_setup_password_continue'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isWorking
              ? const QuarkLoader(size: 20)
              : const Text('Continue'),
        ),
      ],
    );
  }
}
