import 'package:material_ui/material_ui.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Shared re-authentication prompt shown when an already-authenticated session
/// lacks its client-side encryption keys — such as a session upgraded from
/// before session-scoped key caching (#6119), manually cleared browser/device
/// storage while a session cookie remained, or a QR connect-code sign-in
/// (#2345).
///
/// Enters the account's Quark password once to unlock and persist both Chat and
/// Vault together ([AuthService.unlockSessionKeys]), with a **Sign out**
/// fallback when the user prefers to sign in from `/login`.
///
/// Key: `session_reauth_prompt` on the underlying [VaultPasswordForm].
class SessionReauthPrompt extends StatefulWidget {
  /// Creates the shared session re-authentication prompt.
  const SessionReauthPrompt({
    this.onUnlock = AuthService.unlockSessionKeys,
    this.onSignOut = AuthService.logout,
    this.isBusy = false,
    this.error,
    super.key,
  });

  /// Unlocks and persists both Chat and Vault keys for the current session.
  final Future<void> Function(String password) onUnlock;

  /// Signs out of the current session. Pass null to hide **Sign out**.
  final Future<void> Function()? onSignOut;

  /// Optional external busy state when the caller manages async state itself.
  final bool isBusy;

  /// Optional external error text when [onUnlock] records errors externally.
  final String? error;

  @override
  State<SessionReauthPrompt> createState() => _SessionReauthPromptState();
}

class _SessionReauthPromptState extends State<SessionReauthPrompt> {
  bool _busy = false;
  Object? _error;

  Future<void> _submit(String password) async {
    if (_busy || widget.isBusy || password.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onUnlock(password);
    } catch (e) {
      if (mounted) {
        setState(() => _error = e);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _signOut() async {
    final onSignOut = widget.onSignOut;
    if (_busy || widget.isBusy || onSignOut == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await onSignOut();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error != null
        ? Errors.message(_error, 'confirm your password')
        : widget.error;
    return VaultPasswordForm(
      key: const ValueKey('session_reauth_prompt'),
      icon: QuarkIcons.lock_outline,
      title: 'Confirm your Quark password',
      message:
          'Enter the password you sign in to Quark with once to finish '
          'unlocking your encrypted messages and vault for this session.',
      submitLabel: 'Continue',
      isBusy: _busy || widget.isBusy,
      error: error,
      secondaryLabel: widget.onSignOut == null ? null : 'Sign out',
      onSecondary: widget.onSignOut == null ? null : _signOut,
      onSubmit: (password, _, [_ = '']) => _submit(password),
    );
  }
}
