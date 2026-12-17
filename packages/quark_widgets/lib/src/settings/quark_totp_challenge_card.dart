import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Sign-in challenge card requesting a 6-digit RFC 6238 authenticator code
/// after password verification (#1341).
///
/// Pure data-in, callbacks-out: the caller keeps the entered credentials in
/// memory, submits the code via [onSubmit], feeds [isLoading] and [error] back
/// in, and handles navigation for [onBack] and [onRecover].
///
/// Key prefixes: `totp_challenge_code_field`, `totp_challenge_error`,
/// `totp_challenge_submit`, `totp_challenge_back`, and
/// `totp_challenge_recover`.
///
/// ```dart
/// QuarkTotpChallengeCard(
///   username: 'alice',
///   onSubmit: (code) => submitTotp(code),
///   onBack: () => backToPassword(),
///   onRecover: () => goToRecover(),
/// );
/// ```
class QuarkTotpChallengeCard extends StatefulWidget {
  /// Creates the sign-in authenticator challenge card.
  const QuarkTotpChallengeCard({
    required this.username,
    required this.onSubmit,
    required this.onBack,
    this.onRecover,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// Account username being verified.
  final String username;

  /// Called with the entered 6-digit authenticator code.
  final ValueChanged<String> onSubmit;

  /// Called when the user returns to the username/password form.
  final VoidCallback onBack;

  /// Optional callback to open the recovery phrase fallback flow.
  final VoidCallback? onRecover;

  /// Whether sign-in is in flight; disables controls and shows a loader.
  final bool isLoading;

  /// Inline error text from the last attempt, or null.
  final String? error;

  @override
  State<QuarkTotpChallengeCard> createState() => _QuarkTotpChallengeCardState();
}

class _QuarkTotpChallengeCardState extends State<QuarkTotpChallengeCard> {
  final _codeController = TextEditingController();

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  bool get _canSubmit => !widget.isLoading && _codeController.text.length == 6;

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(_codeController.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              QuarkIcons.verified_outlined,
              size: 48,
              color: tokens.primary,
              semanticLabel: 'Two-factor authentication',
            ),
            SizedBox(height: tokens.spacingSm),
            Text(
              'Two-factor authentication',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: tokens.foreground,
              ),
              textAlign: TextAlign.center,
            ),
            SizedBox(height: tokens.spacingXs),
            Text(
              'Enter the 6-digit code from your authenticator app for '
              '${widget.username}.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
              textAlign: TextAlign.center,
            ),
            if (widget.error != null) ...[
              SizedBox(height: tokens.spacingMd),
              Container(
                key: const ValueKey('totp_challenge_error'),
                padding: EdgeInsets.all(tokens.spacingSm),
                decoration: BoxDecoration(
                  color: tokens.input,
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  border: Border.all(color: tokens.error),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(QuarkIcons.error_outline, color: tokens.error),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Text(
                        widget.error!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: tokens.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            SizedBox(height: tokens.spacingMd),
            TextField(
              key: const ValueKey('totp_challenge_code_field'),
              controller: _codeController,
              enabled: !widget.isLoading,
              autofocus: true,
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
                prefixIcon: Icon(QuarkIcons.lock_outline),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            SizedBox(height: tokens.spacingMd),
            FilledButton(
              key: const ValueKey('totp_challenge_submit'),
              onPressed: _canSubmit ? _submit : null,
              child: widget.isLoading
                  ? const QuarkLoader(size: 20)
                  : const Text('Verify and sign in'),
            ),
            SizedBox(height: tokens.spacingSm),
            TextButton(
              key: const ValueKey('totp_challenge_back'),
              onPressed: widget.isLoading ? null : widget.onBack,
              child: const Text('Back to password'),
            ),
            if (widget.onRecover != null)
              TextButton(
                key: const ValueKey('totp_challenge_recover'),
                onPressed: widget.isLoading ? null : widget.onRecover,
                child: const Text('Lost authenticator? Use recovery phrase'),
              ),
          ],
        ),
      ),
    );
  }
}
