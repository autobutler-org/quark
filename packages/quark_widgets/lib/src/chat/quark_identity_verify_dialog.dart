import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/copy_button.dart';
import '../core/quark_loader.dart';
import '../core/quark_tint_badge.dart';
import '../models/chat_member_item.dart';
import '../theme/quark_tokens.dart';

/// Shows a member's chat safety number so two people can compare it out of
/// band and mark the member's identity key verified on this device (#2748).
///
/// Reflects [status]: when [ChatMemberTrustStatus.changed], explains that the
/// member's key changed and offers `"Re-verify identity"`; when
/// [ChatMemberTrustStatus.unverified], offers `"Mark verified"`; when
/// [ChatMemberTrustStatus.verified], offers `"Remove verification"` if
/// [onClearVerification] is given.
///
/// It does not close itself: [onMarkVerified], [onClearVerification], and
/// [onCancel] fire, and the caller manages state and pops the dialog.
///
/// Key prefixes: `identity_verify_dialog` on the dialog,
/// `identity_verify_status` on the status badge,
/// `identity_verify_safety_number` on the safety number text,
/// `identity_verify_error` on any error message, `identity_verify_confirm` on
/// the verify button, `identity_verify_clear` on the remove-verification
/// button, `identity_verify_cancel` on the cancel button, and `copy_button`
/// when [onCopy] is supplied.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => QuarkIdentityVerifyDialog(
///     memberName: 'Bob',
///     status: ChatMemberTrustStatus.unverified,
///     safetyNumber:
///         '01234 56789 01234 56789 01234 56789 '
///         '01234 56789 01234 56789 01234 56789',
///     onMarkVerified: verify,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class QuarkIdentityVerifyDialog extends StatelessWidget {
  /// Creates the identity verification dialog for [memberName].
  const QuarkIdentityVerifyDialog({
    required this.memberName,
    required this.status,
    required this.onCancel,
    this.safetyNumber,
    this.isLoading = false,
    this.error,
    this.isSubmitting = false,
    this.onCopy,
    this.onMarkVerified,
    this.onClearVerification,
    super.key,
  });

  /// The member whose identity key is being reviewed.
  final String memberName;

  /// Current local trust status for [memberName]'s identity key.
  final ChatMemberTrustStatus status;

  /// Deterministic 60-digit safety number formatted in 5-digit groups, or null
  /// while loading or when the member has no published chat keys yet.
  final String? safetyNumber;

  /// Whether the member's public keys are still loading.
  final bool isLoading;

  /// A sentence saying why keys could not be loaded or verified, composed by
  /// the caller.
  final String? error;

  /// Whether a verification update is in progress. Disables actions and shows
  /// a loader on the primary button.
  final bool isSubmitting;

  /// Copies [safetyNumber] to the clipboard when tapped. Null hides the copy
  /// button.
  final Future<void> Function(String text)? onCopy;

  /// Called when the user confirms the safety number matches. Disabled while
  /// loading, submitting, or when [safetyNumber] is null.
  final VoidCallback? onMarkVerified;

  /// Called when the user removes verification for an already-verified key.
  final VoidCallback? onClearVerification;

  /// Called when the dialog is dismissed without verifying.
  final VoidCallback onCancel;

  /// Human-readable label for [status].
  static String statusLabelOf(ChatMemberTrustStatus status) => switch (status) {
    ChatMemberTrustStatus.verified => 'Verified',
    ChatMemberTrustStatus.unverified => 'Not verified yet',
    ChatMemberTrustStatus.changed => 'Identity key changed',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final safetyNumber = this.safetyNumber;
    final error = this.error;
    final onCopy = this.onCopy;
    final onMarkVerified = this.onMarkVerified;
    final onClearVerification = this.onClearVerification;
    final (statusIcon, statusColor) = switch (status) {
      ChatMemberTrustStatus.verified => (
        QuarkIcons.verified_outlined,
        tokens.success,
      ),
      ChatMemberTrustStatus.changed => (
        QuarkIcons.warning_amber,
        tokens.warning,
      ),
      ChatMemberTrustStatus.unverified => (
        QuarkIcons.shield_outlined,
        tokens.secondaryForeground,
      ),
    };

    return AlertDialog(
      key: const ValueKey('identity_verify_dialog'),
      scrollable: true,
      title: Row(
        children: [
          Icon(statusIcon, size: 22, color: statusColor),
          SizedBox(width: tokens.spacingSm),
          Expanded(child: Text('Verify $memberName')),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: QuarkTintBadge(
                key: const ValueKey('identity_verify_status'),
                label: statusLabelOf(status),
                color: statusColor,
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            if (status == ChatMemberTrustStatus.changed)
              DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.sidebar,
                  border: Border.all(color: tokens.warning),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Padding(
                  padding: EdgeInsets.all(tokens.spacingSm),
                  child: Text(
                    "This member's identity key changed. Ask them to confirm "
                    'this safety number in person or another trusted way '
                    'before continuing.',
                    style: TextStyle(color: tokens.foreground),
                  ),
                ),
              )
            else
              Text(
                status == ChatMemberTrustStatus.verified
                    ? "You have verified $memberName's identity key on this "
                          'device. Compare this safety number again anytime '
                          'to double-check.'
                    : 'Compare this safety number with $memberName in person '
                          'or another trusted way to confirm the Quark '
                          "hasn't substituted their key.",
                style: TextStyle(color: tokens.secondaryForeground),
              ),
            SizedBox(height: tokens.spacingMd),
            if (isLoading)
              Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.spacingMd),
                child: const Center(child: QuarkLoader()),
              )
            else if (error != null)
              Text(
                error,
                key: const ValueKey('identity_verify_error'),
                style: TextStyle(color: tokens.error),
              )
            else if (safetyNumber == null)
              Text(
                "$memberName hasn't set up chat encryption yet.",
                style: TextStyle(color: tokens.mutedForeground),
              )
            else ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.input,
                  border: Border.all(color: tokens.border),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Padding(
                  padding: EdgeInsets.all(tokens.spacingMd),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Safety number',
                        style: TextStyle(
                          color: tokens.secondaryForeground,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: tokens.spacingSm),
                      SelectableText(
                        safetyNumber,
                        key: const ValueKey('identity_verify_safety_number'),
                        style: TextStyle(
                          color: tokens.foreground,
                          fontFamily: 'monospace',
                          fontSize: 15,
                          height: 1.6,
                          letterSpacing: 0.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (onCopy != null) ...[
                SizedBox(height: tokens.spacingSm),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: CopyButton(
                    text: safetyNumber,
                    onCopy: onCopy,
                    variant: CopyButtonVariant.outlined,
                    label: 'Copy safety number',
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('identity_verify_cancel'),
          onPressed: isSubmitting ? null : onCancel,
          child: const Text('Cancel'),
        ),
        if (status == ChatMemberTrustStatus.verified &&
            onClearVerification != null)
          OutlinedButton(
            key: const ValueKey('identity_verify_clear'),
            onPressed: isSubmitting ? null : onClearVerification,
            child: const Text('Remove verification'),
          ),
        if (status != ChatMemberTrustStatus.verified && onMarkVerified != null)
          FilledButton(
            key: const ValueKey('identity_verify_confirm'),
            onPressed: isLoading || isSubmitting || safetyNumber == null
                ? null
                : onMarkVerified,
            child: isSubmitting
                ? const QuarkLoader(size: 20)
                : Text(
                    status == ChatMemberTrustStatus.changed
                        ? 'Re-verify identity'
                        : 'Mark verified',
                  ),
          ),
      ],
    );
  }
}
