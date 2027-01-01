import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/add_recovery_phrase_wrap_controller.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Dialog that asks for the account password and existing recovery phrase so
/// chat and vault keys can carry a recovery-phrase wrap (#3530).
///
/// Keys: `add_recovery_phrase_password_field`,
/// `add_recovery_phrase_password_visibility`, `add_recovery_phrase_field`,
/// `add_recovery_phrase_error`, `add_recovery_phrase_cancel`,
/// `add_recovery_phrase_submit`.
class AddRecoveryPhraseWrapDialog extends StatefulWidget {
  /// Creates the dialog body.
  const AddRecoveryPhraseWrapDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Shows the dialog using [controller] (or a fresh default controller) and
  /// returns true when the phrase backup was stored.
  static Future<bool> show(
    BuildContext context, {
    AddRecoveryPhraseWrapController? controller,
  }) async {
    final owned = controller == null;
    final resolved = controller ?? AddRecoveryPhraseWrapController();
    final saved = await QuarkWidget.showDialog<bool>(
      context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: resolved,
        builder: (dialogContext, _) => AddRecoveryPhraseWrapDialog(
          isWorking: resolved.isWorking,
          error: resolved.error,
          onCancel: () => Navigator.of(dialogContext).pop(false),
          onSubmit: (password, phrase) async {
            final ok = await resolved.submit(
              password: password,
              recoveryPhrase: phrase,
            );
            if (ok && dialogContext.mounted) {
              Navigator.of(dialogContext).pop(true);
            }
          },
        ),
      ),
    );
    if (owned) resolved.dispose();
    return saved == true;
  }

  /// Called with `(password, recoveryPhrase)` when submitted.
  final Future<void> Function(String password, String recoveryPhrase) onSubmit;

  /// Called when the user cancels.
  final VoidCallback onCancel;

  /// Whether submission is in progress.
  final bool isWorking;

  /// User-facing error from [Errors], or null.
  final String? error;

  @override
  State<AddRecoveryPhraseWrapDialog> createState() =>
      _AddRecoveryPhraseWrapDialogState();
}

class _AddRecoveryPhraseWrapDialogState
    extends State<AddRecoveryPhraseWrapDialog> {
  final _passwordController = TextEditingController();
  final _phraseController = TextEditingController();

  @override
  void dispose() {
    _passwordController.dispose();
    _phraseController.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !widget.isWorking &&
      _passwordController.text.isNotEmpty &&
      _phraseController.text.trim().isNotEmpty;

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(_passwordController.text, _phraseController.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.error;
    return QuarkWidget.alertDialog(
      title: const Text('Add recovery phrase backup'),
      scrollable: true,
      content: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter your Quark password and recovery phrase so an account '
              'recovery keeps your vault and messages. Quark checks both '
              'before storing anything.',
            ),
            const SizedBox(height: 16),
            QuarkPasswordField(
              key: const ValueKey('add_recovery_phrase_password_field'),
              controller: _passwordController,
              labelText: 'Quark password',
              visibilityLabel: 'Quark password',
              visibilityKey: const ValueKey(
                'add_recovery_phrase_password_visibility',
              ),
              autofillHints: const [AutofillHints.password],
              enabled: !widget.isWorking,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('add_recovery_phrase_field'),
              controller: _phraseController,
              enabled: !widget.isWorking,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Recovery phrase',
                hintText: 'word-word-word-…',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(
                error,
                key: const ValueKey('add_recovery_phrase_error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('add_recovery_phrase_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('add_recovery_phrase_submit'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isWorking
              ? const QuarkLoader(size: 20)
              : const Text('Save'),
        ),
      ],
    );
  }
}
