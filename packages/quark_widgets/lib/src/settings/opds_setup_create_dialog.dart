// cspell:ignore opds OPDS Kobo
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../core/quark_password_field.dart';
import '../theme/quark_tokens.dart';

/// Dialog body for creating a scoped OPDS reading app password (#4921).
///
/// Asks for a friendly device label and re-confirms the account's current
/// Quark password before minting a one-time reading app password. Pure data
/// in, callbacks out: the caller derives the auth key, calls the API, and
/// passes [isWorking] and [error] back in.
///
/// Key prefixes: `opds_setup_label_field`, `opds_setup_password_field`,
/// `opds_setup_password_visibility`, `opds_setup_create_error`,
/// `opds_setup_create_cancel`, and `opds_setup_create_submit`.
///
/// ```dart
/// OpdsSetupCreateDialog(
///   onSubmit: (label, password) => create(label: label, password: password),
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class OpdsSetupCreateDialog extends StatefulWidget {
  /// Creates the add-reading-app dialog body.
  const OpdsSetupCreateDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Called with the trimmed device label and entered current Quark password.
  final void Function(String label, String password) onSubmit;

  /// Called when the user cancels without creating a password.
  final VoidCallback onCancel;

  /// Whether the creation request is in flight.
  final bool isWorking;

  /// Inline error copy from the last attempt, or null.
  final String? error;

  @override
  State<OpdsSetupCreateDialog> createState() => _OpdsSetupCreateDialogState();
}

class _OpdsSetupCreateDialogState extends State<OpdsSetupCreateDialog> {
  final _labelController = TextEditingController();
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();

  @override
  void dispose() {
    _labelController.dispose();
    _passwordController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !widget.isWorking &&
      _labelController.text.trim().isNotEmpty &&
      _passwordController.text.isNotEmpty;

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(_labelController.text.trim(), _passwordController.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return AlertDialog(
      title: const Text('Add reading app'),
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Name the device and enter your current Quark password to '
                'create a password that only opens your books.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              TextField(
                key: const ValueKey('opds_setup_label_field'),
                controller: _labelController,
                enabled: !widget.isWorking,
                autofocus: true,
                maxLength: 64,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Device name',
                  hintText: 'Kindle Paperwhite, Kobo Clara, iPad',
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _passwordFocus.requestFocus(),
              ),
              SizedBox(height: tokens.spacingMd),
              QuarkPasswordField(
                key: const ValueKey('opds_setup_password_field'),
                controller: _passwordController,
                focusNode: _passwordFocus,
                enabled: !widget.isWorking,
                labelText: 'Current Quark password',
                visibilityLabel: 'current password',
                visibilityKey: const ValueKey('opds_setup_password_visibility'),
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  widget.error!,
                  key: const ValueKey('opds_setup_create_error'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('opds_setup_create_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('opds_setup_create_submit'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isWorking
              ? const QuarkLoader(size: 20)
              : const Text('Create password'),
        ),
      ],
    );
  }
}
