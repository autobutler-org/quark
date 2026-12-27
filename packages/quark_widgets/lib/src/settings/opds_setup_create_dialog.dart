// cspell:ignore opds OPDS Kobo
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../core/quark_password_field.dart';
import '../models/opds_setup_models.dart';
import '../theme/quark_tokens.dart';

/// Dialog body for creating a scoped device password: an OPDS reading app
/// password (#4921) by default, or a music app password with
/// [DeviceAppCopy.musicApps] (#5424).
///
/// With [accessOptions] it also asks what the device may do, as a network
/// drive password that can change files or only view them (#5442). The
/// choice is the caller's: [selectedAccess] in, [onAccessChanged] out.
///
/// Asks for a friendly device label and re-confirms the account's current
/// Quark password before minting a one-time app password. Pure data
/// in, callbacks out: the caller derives the auth key, calls the API, and
/// passes [isWorking] and [error] back in.
///
/// Key prefixes: `opds_setup_label_field`, `opds_setup_password_field`,
/// `opds_setup_password_visibility`, `opds_setup_create_error`,
/// `opds_setup_create_cancel`, `opds_setup_create_submit`, and
/// `opds_setup_access_<id>` on each access choice. With another [copy] every
/// key starts with its [DeviceAppCopy.keyPrefix] instead.
///
/// ```dart
/// OpdsSetupCreateDialog(
///   onSubmit: (label, password) => create(label: label, password: password),
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class OpdsSetupCreateDialog extends StatefulWidget {
  /// Creates the add-device dialog body.
  const OpdsSetupCreateDialog({
    required this.onSubmit,
    required this.onCancel,
    this.copy = DeviceAppCopy.readingApps,
    this.accessOptions = const [],
    this.selectedAccess,
    this.onAccessChanged,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// What the new password may be allowed to do. Empty shows no choice.
  final List<DeviceAccessOption> accessOptions;

  /// The [DeviceAccessOption.id] chosen now.
  final String? selectedAccess;

  /// Called with a [DeviceAccessOption.id] when the user picks it.
  final ValueChanged<String>? onAccessChanged;

  /// Called with the trimmed device label and entered current Quark password.
  final void Function(String label, String password) onSubmit;

  /// Title, intro sentence, device-name hint, and key prefix for this kind of
  /// app. Defaults to reading apps.
  final DeviceAppCopy copy;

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
    final copy = widget.copy;
    final prefix = copy.keyPrefix;

    return AlertDialog(
      title: Text(copy.addLabel),
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                copy.createIntro,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              TextField(
                key: ValueKey('${prefix}_label_field'),
                controller: _labelController,
                enabled: !widget.isWorking,
                autofocus: true,
                maxLength: 64,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Device name',
                  hintText: copy.deviceHint,
                  counterText: '',
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _passwordFocus.requestFocus(),
              ),
              if (widget.accessOptions.isNotEmpty) ...[
                SizedBox(height: tokens.spacingMd),
                Text(
                  'This device',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
                SizedBox(height: tokens.spacingXs),
                Wrap(
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  children: [
                    for (final option in widget.accessOptions)
                      ChoiceChip(
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        key: ValueKey('${prefix}_access_${option.id}'),
                        label: Text(option.label),
                        selected: option.id == widget.selectedAccess,
                        onSelected: widget.isWorking
                            ? null
                            : (_) => widget.onAccessChanged?.call(option.id),
                      ),
                  ],
                ),
              ],
              SizedBox(height: tokens.spacingMd),
              QuarkPasswordField(
                key: ValueKey('${prefix}_password_field'),
                controller: _passwordController,
                focusNode: _passwordFocus,
                enabled: !widget.isWorking,
                labelText: 'Current Quark password',
                visibilityLabel: 'current password',
                visibilityKey: ValueKey('${prefix}_password_visibility'),
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  widget.error!,
                  key: ValueKey('${prefix}_create_error'),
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
          key: ValueKey('${prefix}_create_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: ValueKey('${prefix}_create_submit'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isWorking
              ? const QuarkLoader(size: 20)
              : const Text('Create password'),
        ),
      ],
    );
  }
}
