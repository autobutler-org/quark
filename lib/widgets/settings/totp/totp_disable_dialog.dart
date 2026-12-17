import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/settings/change_password/change_password_field.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Confirmation dialog for disabling TOTP two-factor authentication (#1341).
///
/// Requires both the current password and a valid 6-digit authenticator code.
///
/// Keys: `totp_disable_password_field`, `totp_disable_password_visibility`,
/// `totp_disable_code_field`, `totp_disable_error`, `totp_disable_cancel`, and
/// `totp_disable_submit`.
class TotpDisableDialog extends StatefulWidget {
  /// Creates the disable TOTP confirmation dialog body.
  const TotpDisableDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Called with the entered current password and 6-digit code.
  final void Function(String password, String code) onSubmit;

  /// Called when the user cancels disabling two-factor authentication.
  final VoidCallback onCancel;

  /// Whether the disable request is in flight.
  final bool isWorking;

  /// Inline error copy from the last attempt, or null.
  final String? error;

  @override
  State<TotpDisableDialog> createState() => _TotpDisableDialogState();
}

class _TotpDisableDialogState extends State<TotpDisableDialog> {
  final _passwordController = TextEditingController();
  final _codeController = TextEditingController();

  @override
  void dispose() {
    _passwordController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !widget.isWorking &&
      _passwordController.text.isNotEmpty &&
      _codeController.text.length == 6;

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(_passwordController.text, _codeController.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return QuarkWidget.alertDialog(
      title: const Text('Disable two-factor authentication'),
      scrollable: true,
      content: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter your current password and a 6-digit code from your '
              'authenticator app to turn off two-factor authentication.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            ChangePasswordField(
              keyPrefix: 'totp_disable_password',
              label: 'Current password',
              controller: _passwordController,
              autofillHints: const [AutofillHints.password],
              enabled: !widget.isWorking,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            SizedBox(height: tokens.spacingSm),
            TextField(
              key: const ValueKey('totp_disable_code_field'),
              controller: _codeController,
              enabled: !widget.isWorking,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              decoration: const InputDecoration(
                labelText: '6-digit code',
                hintText: '000000',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            if (widget.error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                widget.error!,
                key: const ValueKey('totp_disable_error'),
                style: TextStyle(color: tokens.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('totp_disable_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('totp_disable_submit'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isWorking
              ? const QuarkLoader(size: 20)
              : const Text('Disable'),
        ),
      ],
    );
  }
}
