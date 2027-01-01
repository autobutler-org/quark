import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/router.dart';
import 'package:quark/widgets/login/back_to_sign_in.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/error_banner.dart';
import 'package:quark/widgets/login/confirm_legacy_downgrade_dialog.dart';
import 'package:quark/widgets/setup/recovery_phrase_step.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Password recovery screen — resets password using the recovery phrase.
///
/// A recovery with a phrase the Quark made gives the account a new one the
/// app generated (#2430), which replaces the form until it is acknowledged.
class RecoverPage extends StatefulWidget {
  final VoidCallback? onRecoverSuccess;

  /// The username typed on the login form, if any, so it need not be retyped.
  final String? initialUsername;

  const RecoverPage({super.key, this.onRecoverSuccess, this.initialUsername});

  @override
  State<RecoverPage> createState() => _RecoverPageState();
}

class _RecoverPageState extends State<RecoverPage> {
  final _formKey = GlobalKey<FormState>();
  late final _usernameController = TextEditingController(
    text: widget.initialUsername,
  );
  final _phraseController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _loading = false;
  String? _error;

  /// The new phrase a recovery gave the account, shown until acknowledged.
  String? _newPhrase;
  bool _phraseAcknowledged = false;
  bool _vaultNotRecovered = false;

  @override
  void dispose() {
    _usernameController.dispose();
    _phraseController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() => _submitWith(allowLegacyDowngrade: false);

  Future<void> _submitWith({required bool allowLegacyDowngrade}) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await AuthService.recover(
        username: _usernameController.text.trim(),
        recoveryPhrase: _phraseController.text.trim(),
        newPassword: _passwordController.text,
        allowLegacyDowngrade: allowLegacyDowngrade,
      );
      if (!mounted) return;
      if (result.recoveryPhrase != null || result.vaultNotRecovered) {
        setState(() {
          _newPhrase = result.recoveryPhrase;
          _vaultNotRecovered = result.vaultNotRecovered;
          _loading = false;
        });
        return;
      }
      _finish();
    } on UnexpectedLegacyClaimException catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      final confirmed = await confirmLegacyDowngradeDialog(context, e);
      if (confirmed && mounted) {
        await _submitWith(allowLegacyDowngrade: true);
      }
    } catch (e) {
      debugPrint('[recover_page.dart] Error: $e');
      if (!mounted) return;
      setState(() {
        // An unreachable Quark is not a rejected request; saying so plainly
        // beats a socket error in a form's error banner (#1637).
        _error = Errors.message(e, 'reset your password');
        _loading = false;
      });
    }
  }

  /// Leaves for sign-in once the password is reset and any new phrase has
  /// been acknowledged.
  void _finish() {
    if (widget.onRecoverSuccess != null) {
      widget.onRecoverSuccess!();
      return;
    }
    // Say it worked, and carry the username over: the user has just proved
    // who they are twice and should not type it a third time (#2029).
    context.go(
      Uri(
        path: AppRoutes.login,
        queryParameters: {
          'reset': '1',
          'username': _usernameController.text.trim(),
        },
      ).toString(),
    );
  }

  /// The page is reached with `go`, so nothing sits under it to pop (#2063).
  void _backToSignIn() => context.go(AppRoutes.login);

  /// Notice shown after recovery when the account had a vault without a
  /// working recovery-phrase wrap (#3530).
  Widget _vaultLostCard(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Card(
      key: const ValueKey('recover_vault_lost_notice'),
      color: tokens.warning.withValues(alpha: 0.15),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(QuarkIcons.info_outline, color: tokens.warning),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(
                    'Your vault stayed behind',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.spacingSm),
            const Text(
              'Your password was updated, but your vault had no recovery '
              'phrase backup, so this recovery could not carry it over. Open '
              'Vault after signing in and choose Start over to set up a new '
              'vault.',
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return BackToSignIn(
      enabled: _newPhrase == null && !_vaultNotRecovered,
      child: Scaffold(
        appBar: ChromeAppBar(title: const Text('Recover account')),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: _newPhrase != null
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_vaultNotRecovered) ...[
                            _vaultLostCard(context),
                            const SizedBox(height: 16),
                          ],
                          RecoveryPhraseStep(
                            phrase: _newPhrase!,
                            username: _usernameController.text.trim(),
                            acknowledged: _phraseAcknowledged,
                            onAcknowledgedChanged: (value) => setState(
                              () => _phraseAcknowledged = value ?? false,
                            ),
                            onContinue: _finish,
                          ),
                        ],
                      )
                    : _vaultNotRecovered
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _vaultLostCard(context),
                          const SizedBox(height: 24),
                          FilledButton(
                            key: const ValueKey('recover_vault_lost_continue'),
                            onPressed: _finish,
                            child: const Text('Continue'),
                          ),
                        ],
                      )
                    : Form(
                        key: _formKey,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Icon(
                              QuarkIcons.key,
                              size: 48,
                              color: theme.colorScheme.primary,
                              semanticLabel: 'Recovery',
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Reset your password',
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Enter your username and recovery phrase, then choose a new password.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.6,
                                ),
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 24),

                            if (_error != null) ...[
                              ErrorBanner(message: _error!),
                              const SizedBox(height: 16),
                            ],

                            // One group, so on web the browser sees the password inputs beside
                            // the username one: Flutter puts a DOM input only behind the focused
                            // field and the rest of its group (#3591).
                            AutofillGroup(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TextFormField(
                                    controller: _usernameController,
                                    decoration: const InputDecoration(
                                      labelText: 'Username',
                                      border: OutlineInputBorder(),
                                      prefixIcon: Icon(
                                        QuarkIcons.person_outline,
                                      ),
                                    ),
                                    textInputAction: TextInputAction.next,
                                    autocorrect: false,
                                    autofillHints: const [
                                      AutofillHints.username,
                                    ],
                                    validator: (v) =>
                                        (v == null || v.trim().isEmpty)
                                        ? 'Username is required'
                                        : null,
                                  ),
                                  const SizedBox(height: 16),

                                  TextFormField(
                                    controller: _phraseController,
                                    decoration: const InputDecoration(
                                      labelText: 'Recovery phrase',
                                      hintText: 'word-word-word-…',
                                      // The phrase was last seen at setup, an account
                                      // request, or a first sign-in, possibly months ago
                                      // (#2034).
                                      helperText:
                                          'The words Quark showed once when your account '
                                          'was set up, joined by hyphens, in the same order.',
                                      helperMaxLines: 3,
                                      border: OutlineInputBorder(),
                                      prefixIcon: Icon(QuarkIcons.key),
                                    ),
                                    textInputAction: TextInputAction.next,
                                    autocorrect: false,
                                    validator: (v) =>
                                        (v == null || v.trim().isEmpty)
                                        ? 'Recovery phrase is required'
                                        : null,
                                  ),
                                  const SizedBox(height: 16),

                                  QuarkPasswordField(
                                    controller: _passwordController,
                                    labelText: 'New password',
                                    helperText: 'At least 8 characters',
                                    showLockIcon: true,
                                    textInputAction: TextInputAction.next,
                                    autofillHints: const [
                                      AutofillHints.newPassword,
                                    ],
                                    validator: (v) {
                                      if (v == null || v.isEmpty) {
                                        return 'Password is required';
                                      }
                                      if (v.length < 8) {
                                        return 'Password must be at least 8 characters';
                                      }
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: 8),
                                  // The same meter the setup form shows. Choosing a password
                                  // here is the same decision it is there, and it was the
                                  // one place in the app that asked for one without saying
                                  // how strong it was (#2031). Listening here, rather than
                                  // setState on the page, keeps the field from rebuilding
                                  // on each character (#2021).
                                  ListenableBuilder(
                                    listenable: _passwordController,
                                    builder: (context, _) =>
                                        PasswordStrengthBar(
                                          password: _passwordController.text,
                                        ),
                                  ),
                                  const SizedBox(height: 8),

                                  QuarkPasswordField(
                                    controller: _confirmController,
                                    labelText: 'Confirm new password',
                                    showLockIcon: true,
                                    textInputAction: TextInputAction.done,
                                    autofillHints: const [
                                      AutofillHints.newPassword,
                                    ],
                                    onSubmitted: (_) =>
                                        _loading ? null : _submit(),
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
                            const SizedBox(height: 24),

                            FilledButton(
                              onPressed: _loading ? null : _submit,
                              child: _loading
                                  ? const QuarkLoader(size: 20)
                                  : const Text('Reset password'),
                            ),
                            const SizedBox(height: 12),
                            TextButton(
                              key: const ValueKey('recover_back'),
                              onPressed: _loading ? null : _backToSignIn,
                              child: const Text('Back to sign in'),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
