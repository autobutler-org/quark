import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/copy_button.dart';
import '../core/quark_loader.dart';
import '../core/quark_qr_code.dart';
import '../theme/quark_tokens.dart';

/// Dialog body for enrolling an authenticator app in TOTP two-factor
/// authentication (#1341).
///
/// Renders a scannable [QuarkQrCode] for [otpauthUri], a grouped manual Base32
/// setup key with an optional [CopyButton], and a 6-digit verification code
/// field. Pure data-in, callbacks-out: the caller fetches the setup secret,
/// verifies the submitted code, and feeds [isWorking] and [error] back in.
///
/// Key prefixes: `totp_setup_qr`, `totp_setup_secret`, `totp_setup_code_field`,
/// `totp_setup_error`, `totp_setup_cancel`, and `totp_setup_verify`.
///
/// ```dart
/// QuarkTotpSetupDialog(
///   otpauthUri: 'otpauth://totp/Quark:alice?secret=JBSWY3DPEHPK3PXP&issuer=Quark&algorithm=SHA1&digits=6&period=30',
///   secret: 'JBSWY3DPEHPK3PXP',
///   onVerify: (code) => verify(code),
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class QuarkTotpSetupDialog extends StatefulWidget {
  /// Creates the TOTP enrollment dialog body.
  const QuarkTotpSetupDialog({
    required this.otpauthUri,
    required this.secret,
    required this.onVerify,
    required this.onCancel,
    this.onCopySecret,
    this.copyUnavailableReason,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// The `otpauth://totp/...` URI encoded into the QR code.
  final String otpauthUri;

  /// The unpadded uppercase Base32 setup secret for manual entry.
  final String secret;

  /// Called with the entered 6-digit code when the user taps Verify or submits.
  final ValueChanged<String> onVerify;

  /// Called when the user cancels setup.
  final VoidCallback onCancel;

  /// Called with the raw [secret] when the user taps the copy button.
  /// Passing null hides the copy button.
  final Future<void> Function(String text)? onCopySecret;

  /// Optional tooltip explaining why copying is disabled right now.
  final String? copyUnavailableReason;

  /// Whether verification is in flight; disables inputs and shows a loader.
  final bool isWorking;

  /// Inline error copy for a failed verification attempt, or null.
  final String? error;

  /// Groups a Base32 [secret] into 4-character blocks separated by spaces so it
  /// is easier to transcribe into an authenticator app manually.
  static String formatSecret(String secret) {
    final cleaned = secret.replaceAll(RegExp(r'[\s-]+'), '').toUpperCase();
    final buffer = StringBuffer();
    for (var i = 0; i < cleaned.length; i++) {
      if (i > 0 && i % 4 == 0) buffer.write(' ');
      buffer.write(cleaned[i]);
    }
    return buffer.toString();
  }

  @override
  State<QuarkTotpSetupDialog> createState() => _QuarkTotpSetupDialogState();
}

class _QuarkTotpSetupDialogState extends State<QuarkTotpSetupDialog> {
  final _codeController = TextEditingController();

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  bool get _canVerify => !widget.isWorking && _codeController.text.length == 6;

  void _submit() {
    if (!_canVerify) return;
    widget.onVerify(_codeController.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final formattedSecret = QuarkTotpSetupDialog.formatSecret(widget.secret);

    return AlertDialog(
      title: const Text('Set up two-factor authentication'),
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Scan this QR code with your authenticator app, or enter the '
              'setup key manually, then enter the 6-digit code to finish.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                child: QuarkQrCode(
                  key: const ValueKey('totp_setup_qr'),
                  data: widget.otpauthUri,
                  semanticLabel: 'Authenticator app setup QR code',
                  size: 180,
                ),
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            Text(
              'Manual setup key',
              style: theme.textTheme.labelMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(height: tokens.spacingXs),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingSm,
                vertical: tokens.spacingXs,
              ),
              decoration: BoxDecoration(
                color: tokens.input,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                border: Border.all(color: tokens.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      formattedSecret,
                      key: const ValueKey('totp_setup_secret'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontFamily: 'monospace',
                        color: tokens.foreground,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                  if (widget.onCopySecret != null)
                    CopyButton(
                      text: widget.secret,
                      onCopy: widget.onCopySecret!,
                      unavailableReason: widget.copyUnavailableReason,
                    ),
                ],
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            TextField(
              key: const ValueKey('totp_setup_code_field'),
              controller: _codeController,
              enabled: !widget.isWorking,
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
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            if (widget.error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                widget.error!,
                key: const ValueKey('totp_setup_error'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('totp_setup_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('totp_setup_verify'),
          onPressed: _canVerify ? _submit : null,
          child: widget.isWorking
              ? const QuarkLoader(size: 20)
              : const Text('Verify'),
        ),
      ],
    );
  }
}
