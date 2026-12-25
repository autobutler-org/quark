import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/grantable_app.dart';
import '../models/invite_user_input.dart';
import '../theme/quark_tokens.dart';
import 'account_apps_picker.dart';
import 'create_user_dialog.dart';
import 'landing_app_picker.dart';

/// The form an admin fills in to invite a family member (#4450): a username,
/// which apps they can open (starting from [initialApps]), and which app they
/// open on. Unlike `CreateUserDialog`, the admin does not pick a password: the
/// invited person sets their own password when they open the invitation.
///
/// It does not close itself. [onSubmit] receives the validated input and
/// [onCancel] fires on the cancel button. While the invitation is being
/// created the caller passes [isSubmitting], and any refusal comes back in as
/// [error].
///
/// Key prefixes: `invite_user_username`, `invite_user_app_<id>`,
/// `invite_user_landing_app`, `invite_user_cancel`, and `invite_user_submit`.
///
/// ```dart
/// InviteUserDialog(
///   isSubmitting: controller.isCreating,
///   error: createError,
///   onSubmit: createInvitation,
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class InviteUserDialog extends StatefulWidget {
  /// Creates the invite-person form.
  const InviteUserDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isSubmitting = false,
    this.error,
    this.initialApps = GrantableApp.all,
    this.availableApps = GrantableApp.all,
    super.key,
  });

  /// Called with the validated invitation input.
  final ValueChanged<InviteUserInput> onSubmit;

  /// Called when the admin cancels the dialog.
  final VoidCallback onCancel;

  /// Whether the invitation request is in flight.
  final bool isSubmitting;

  /// A plain-language error composed by the caller, or null.
  final String? error;

  /// Apps selected when the dialog opens: the Quark's default apps.
  final Set<GrantableApp> initialApps;

  /// Apps the Quark can grant, which the picker offers. Defaults to every app.
  final Set<GrantableApp> availableApps;

  @override
  State<InviteUserDialog> createState() => _InviteUserDialogState();
}

class _InviteUserDialogState extends State<InviteUserDialog> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  late Set<GrantableApp> _apps = Set.of(widget.initialApps);
  GrantableApp? _landingApp;

  @override
  void dispose() {
    _usernameController.dispose();
    super.dispose();
  }

  String? _validateUsername(String? value) {
    final v = value ?? '';
    if (v.isEmpty) return 'Username is required';
    if (!CreateUserDialog.usernamePattern.hasMatch(v)) {
      return 'Use up to 32 lowercase letters, numbers, dots, dashes or '
          'underscores, starting with a letter or number';
    }
    return null;
  }

  void _submit() {
    if (widget.isSubmitting || !_formKey.currentState!.validate()) return;
    widget.onSubmit(
      InviteUserInput(
        username: _usernameController.text,
        apps: Set.unmodifiable(_apps),
        landingApp: _landingApp,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final automaticLabel = _apps.contains(GrantableApp.photos)
        ? GrantableApp.photos.label
        : LandingAppPicker.automaticAppFor(_apps)?.label;

    return AlertDialog(
      title: const Text('Invite a person'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  "You'll get a QR code and link to share. They'll choose "
                  'their own password and can turn on photo backup in one tap.',
                  style: TextStyle(color: tokens.mutedForeground),
                ),
                SizedBox(height: tokens.spacingMd),
                TextFormField(
                  key: const ValueKey('invite_user_username'),
                  controller: _usernameController,
                  autofocus: true,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Username',
                    helperText:
                        'Lowercase letters, numbers, dots, dashes or '
                        'underscores',
                    helperMaxLines: 2,
                    errorMaxLines: 3,
                    border: OutlineInputBorder(),
                  ),
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateUsername,
                ),
                SizedBox(height: tokens.spacingMd),
                Text('Apps', style: Theme.of(context).textTheme.labelLarge),
                SizedBox(height: tokens.spacingXs),
                AccountAppsPicker(
                  availableApps: widget.availableApps,
                  selected: _apps,
                  keyPrefix: 'invite_user_app',
                  onChanged: widget.isSubmitting
                      ? null
                      : (apps) => setState(() {
                          _apps = apps;
                          if (_landingApp != null &&
                              !apps.contains(_landingApp)) {
                            _landingApp = null;
                          }
                        }),
                ),
                SizedBox(height: tokens.spacingMd),
                LandingAppPicker(
                  availableApps: _apps,
                  selected: _landingApp,
                  labelText: 'Opens on',
                  fieldKey: const ValueKey('invite_user_landing_app'),
                  helperText: automaticLabel == null
                      ? 'Opens Settings when no apps are enabled.'
                      : _landingApp == null
                      ? 'Automatic opens $automaticLabel.'
                      : null,
                  onChanged: widget.isSubmitting
                      ? null
                      : (app) => setState(() => _landingApp = app),
                ),
                if (error != null) ...[
                  SizedBox(height: tokens.spacingSm),
                  Text(error, style: TextStyle(color: tokens.error)),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('invite_user_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('invite_user_submit'),
          onPressed: widget.isSubmitting ? null : _submit,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Create invitation'),
        ),
      ],
    );
  }
}
