import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/grantable_app.dart';
import '../theme/quark_tokens.dart';
import 'account_apps_picker.dart';

/// Asks which apps an account can open (#4118): used when approving a pending
/// request and when editing an existing account's granted apps.
///
/// It does not close itself. [onSubmit] receives the chosen set of
/// [GrantableApp]s and [onCancel] fires on the cancel button; the caller
/// pops the dialog once the Quark accepts the change. While that request is
/// out the caller passes [isSubmitting], and a refusal comes back in as
/// [error], so the dialog stays open with the switches as the admin left them.
///
/// Key prefixes, where `<prefix>` is [keyPrefix]:
/// `<prefix>_explanation`, `<prefix>_<appId>`, `<prefix>_cancel`, and
/// `<prefix>_submit`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => AccountAppsDialog(
///     title: 'Apps for bob',
///     submitLabel: 'Save',
///     initialApps: currentApps,
///     onSubmit: save,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class AccountAppsDialog extends StatefulWidget {
  /// Creates the app-selection dialog titled [title].
  const AccountAppsDialog({
    required this.title,
    required this.submitLabel,
    required this.onSubmit,
    required this.onCancel,
    this.initialApps = GrantableApp.all,
    this.isSubmitting = false,
    this.error,
    this.keyPrefix = 'account_apps',
    super.key,
  });

  /// Dialog heading, such as "Approve dee" or "Apps for bob".
  final String title;

  /// Label for the primary action button, such as "Approve" or "Save".
  final String submitLabel;

  /// Called with the selected apps when the primary button is tapped.
  final ValueChanged<Set<GrantableApp>> onSubmit;

  /// Called when the admin dismisses the dialog through its cancel button.
  final VoidCallback onCancel;

  /// Apps turned on when the dialog opens. Defaults to every grantable app.
  final Set<GrantableApp> initialApps;

  /// Whether a save or approval is in flight. Disables all switches and
  /// buttons.
  final bool isSubmitting;

  /// A sentence saying why the last attempt was refused, composed by the
  /// caller. Shown above the buttons.
  final String? error;

  /// Key prefix shared by the picker and action buttons.
  final String keyPrefix;

  @override
  State<AccountAppsDialog> createState() => _AccountAppsDialogState();
}

class _AccountAppsDialogState extends State<AccountAppsDialog> {
  late Set<GrantableApp> _apps = Set.of(widget.initialApps);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final prefix = widget.keyPrefix;

    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AccountAppsPicker(
                selected: _apps,
                keyPrefix: prefix,
                onChanged: widget.isSubmitting
                    ? null
                    : (apps) => setState(() => _apps = apps),
              ),
              if (error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(error, style: TextStyle(color: tokens.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: ValueKey('${prefix}_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: ValueKey('${prefix}_submit'),
          onPressed: widget.isSubmitting
              ? null
              : () => widget.onSubmit(Set.unmodifiable(_apps)),
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : Text(widget.submitLabel),
        ),
      ],
    );
  }
}
