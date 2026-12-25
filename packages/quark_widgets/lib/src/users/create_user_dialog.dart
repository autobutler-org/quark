import 'package:material_ui/material_ui.dart';

import '../core/password_strength_bar.dart';
import '../core/quark_loader.dart';
import '../models/create_user_input.dart';
import '../models/grantable_app.dart';
import '../theme/quark_tokens.dart';
import 'account_apps_picker.dart';
import 'landing_app_picker.dart';

/// The form an admin fills in to add an account: a username, an initial
/// password typed twice, the grantable apps (starting from
/// [initialApps], the Quark's default apps, #5132), and which granted app the
/// account opens on by default (#4120).
///
/// It does not close itself. [onSubmit] receives the input once every field
/// validates, and [onCancel] fires on the cancel button; the caller that
/// pushed the dialog pops it, usually once the Quark has accepted the account.
/// While that request is out the caller passes [isSubmitting], and a refusal
/// comes back in as [error], so the dialog stays open with what was typed.
///
/// The username follows the Quark's rule: up to 32 lowercase letters,
/// numbers, dots, dashes or underscores, starting with a letter or number. It
/// is checked as typed and never rewritten, so what is submitted is exactly
/// what the admin saw.
///
/// The text fields and app switches are [State] because they are the form's
/// own transient input, thrown away when the dialog closes. The outcome leaves
/// through [onSubmit].
///
/// Key prefixes: `create_user_username`, `create_user_password`,
/// `create_user_confirm`, `create_user_app_explanation`,
/// `create_user_app_<id>`, `create_user_landing_app`, `create_user_cancel`,
/// and `create_user_submit`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => CreateUserDialog(
///     isSubmitting: controller.isCreating,
///     error: createError,
///     onSubmit: create,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class CreateUserDialog extends StatefulWidget {
  /// Creates the add-account form.
  const CreateUserDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isSubmitting = false,
    this.error,
    this.initialApps = GrantableApp.all,
    this.availableApps = GrantableApp.all,
    super.key,
  });

  /// Called with the finished input once every field validates.
  final ValueChanged<CreateUserInput> onSubmit;

  /// Called when the admin dismisses the dialog through its cancel button.
  final VoidCallback onCancel;

  /// Whether the account is being created. Disables both buttons.
  final bool isSubmitting;

  /// A sentence saying why the last attempt was refused, composed by the
  /// caller. Shown above the buttons.
  final String? error;

  /// Apps turned on when the dialog opens: the Quark's default apps, which a
  /// new account follows unless the admin changes them here (#5132).
  final Set<GrantableApp> initialApps;

  /// Apps the Quark can grant, which the picker offers. Defaults to every app.
  final Set<GrantableApp> availableApps;

  /// The rule a new username has to meet, the same one the Quark applies.
  static final RegExp usernamePattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,31}$');

  @override
  State<CreateUserDialog> createState() => _CreateUserDialogState();
}

class _CreateUserDialogState extends State<CreateUserDialog> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  late Set<GrantableApp> _apps = Set.of(widget.initialApps);
  GrantableApp? _landingApp;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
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

  String? _validatePassword(String? value) {
    final v = value ?? '';
    if (v.isEmpty) return 'Password is required';
    if (v.length < 8) return 'Password must be at least 8 characters';
    return null;
  }

  String? _validateConfirm(String? value) =>
      value != _passwordController.text ? 'Passwords do not match' : null;

  void _submit() {
    if (widget.isSubmitting || !_formKey.currentState!.validate()) return;
    widget.onSubmit(
      CreateUserInput(
        username: _usernameController.text,
        password: _passwordController.text,
        apps: Set.unmodifiable(_apps),
        landingApp: _landingApp,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;

    return AlertDialog(
      title: const Text('Add a user'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            // The mode sits on each field, not here: on the Form it
            // validates every field the moment one is touched, so the
            // password errors showed before those fields were used (#2481).
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  key: const ValueKey('create_user_username'),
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
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateUsername,
                ),
                SizedBox(height: tokens.spacingMd),
                TextFormField(
                  key: const ValueKey('create_user_password'),
                  controller: _passwordController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Password',
                    helperText: 'At least 8 characters',
                    border: OutlineInputBorder(),
                  ),
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validatePassword,
                ),
                SizedBox(height: tokens.spacingSm),
                ListenableBuilder(
                  listenable: _passwordController,
                  builder: (context, _) =>
                      PasswordStrengthBar(password: _passwordController.text),
                ),
                SizedBox(height: tokens.spacingSm),
                TextFormField(
                  key: const ValueKey('create_user_confirm'),
                  controller: _confirmController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Confirm password',
                    border: OutlineInputBorder(),
                  ),
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateConfirm,
                ),
                SizedBox(height: tokens.spacingMd),
                Text('Apps', style: Theme.of(context).textTheme.labelLarge),
                SizedBox(height: tokens.spacingXs),
                AccountAppsPicker(
                  availableApps: widget.availableApps,
                  selected: _apps,
                  keyPrefix: 'create_user_app',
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
                  fieldKey: const ValueKey('create_user_landing_app'),
                  helperText: _apps.isEmpty
                      ? 'Opens Settings when no apps are enabled.'
                      : _landingApp == null
                      ? 'Automatic opens '
                            '${LandingAppPicker.automaticAppFor(_apps)!.label}.'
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
          key: const ValueKey('create_user_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('create_user_submit'),
          onPressed: widget.isSubmitting ? null : _submit,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Add user'),
        ),
      ],
    );
  }
}
