import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/password_strength_bar.dart';
import '../../core/quark_loader.dart';
import '../../core/quark_password_field.dart';
import '../../theme/quark_tokens.dart';

/// Step 1 of family-member onboarding (#4450): greets the invited person by
/// username and asks them to pick a password of their own.
class InvitationPasswordStep extends StatefulWidget {
  /// Creates the password step.
  const InvitationPasswordStep({
    required this.username,
    required this.onSubmit,
    this.quarkName,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// The invited person's username, chosen by the admin.
  final String username;

  /// The name of the Quark they are joining, or null for generic wording.
  final String? quarkName;

  /// Called with the validated password once both fields match.
  final ValueChanged<String> onSubmit;

  /// Whether the account is being created.
  final bool isSubmitting;

  /// Plain-language error composed by the caller, or null.
  final String? error;

  @override
  State<InvitationPasswordStep> createState() => _InvitationPasswordStepState();
}

class _InvitationPasswordStepState extends State<InvitationPasswordStep> {
  final _formKey = GlobalKey<FormState>();
  final _confirmFieldKey = GlobalKey<FormFieldState<String>>();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _passwordController.addListener(_onPasswordChanged);
  }

  void _onPasswordChanged() {
    final confirm = _confirmFieldKey.currentState;
    if (confirm != null && confirm.hasInteractedByUser) {
      confirm.validate();
    }
  }

  @override
  void dispose() {
    _passwordController.removeListener(_onPasswordChanged);
    _passwordController.dispose();
    _confirmController.dispose();
    _passwordFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.isSubmitting || !_formKey.currentState!.validate()) return;
    widget.onSubmit(_passwordController.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final quark = widget.quarkName;
    final subtitle = quark != null && quark.isNotEmpty
        ? "You're joining $quark. Choose a password for your account that only "
              'you know.'
        : 'Choose a password for your account that only you know.';

    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(
            QuarkIcons.home,
            size: 56,
            color: theme.colorScheme.primary,
            semanticLabel: 'Quark',
          ),
          SizedBox(height: tokens.spacingMd),
          Text(
            widget.username.isEmpty
                ? 'Create your password'
                : 'Welcome, ${widget.username}',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: tokens.spacingSm),
          Text(
            subtitle,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.mutedForeground,
            ),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: tokens.spacingLg),
          if (widget.error != null) ...[
            Container(
              padding: EdgeInsets.all(tokens.spacingMd),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
              child: Text(
                widget.error!,
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
            SizedBox(height: tokens.spacingMd),
          ],
          AutofillGroup(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QuarkPasswordField(
                  key: const ValueKey('invite_password_field'),
                  controller: _passwordController,
                  focusNode: _passwordFocus,
                  labelText: 'Password',
                  helperText: 'At least 8 characters',
                  showLockIcon: true,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.newPassword],
                  onSubmitted: (_) {
                    FocusScope.of(context).requestFocus(_confirmFocus);
                  },
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: (v) {
                    if (v == null || v.isEmpty) return 'Password is required';
                    if (v.length < 8) {
                      return 'Password must be at least 8 characters';
                    }
                    return null;
                  },
                ),
                SizedBox(height: tokens.spacingSm),
                ListenableBuilder(
                  listenable: _passwordController,
                  builder: (context, _) =>
                      PasswordStrengthBar(password: _passwordController.text),
                ),
                SizedBox(height: tokens.spacingSm),
                QuarkPasswordField(
                  key: const ValueKey('invite_confirm_password_field'),
                  formFieldKey: _confirmFieldKey,
                  controller: _confirmController,
                  focusNode: _confirmFocus,
                  labelText: 'Confirm password',
                  showLockIcon: true,
                  textInputAction: TextInputAction.done,
                  autofillHints: const [AutofillHints.newPassword],
                  onSubmitted: (_) => _submit(),
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: (v) {
                    if (v == null || v.isEmpty) {
                      return 'Please confirm your password';
                    }
                    if (v != _passwordController.text) {
                      return 'Passwords do not match';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          SizedBox(height: tokens.spacingLg),
          FilledButton(
            key: const ValueKey('invite_password_submit'),
            onPressed: widget.isSubmitting ? null : _submit,
            child: widget.isSubmitting
                ? const QuarkLoader(size: 20)
                : const Text('Continue'),
          ),
        ],
      ),
    );
  }
}
