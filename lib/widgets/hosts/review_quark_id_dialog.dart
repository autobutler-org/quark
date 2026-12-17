import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Confirmation dialog comparing a forgotten Quark's new Quark ID beside its
/// previous Quark ID before pinning it (#4873).
///
/// Modeled on the certificate re-pin review dialog (#3182). Uses
/// [ConfirmDeleteDialog] with `keyPrefix: 'review_identity'`, exposing
/// `review_identity_cancel` and `review_identity_confirm`.
class ReviewQuarkIdDialog extends StatelessWidget {
  /// Creates the review dialog.
  const ReviewQuarkIdDialog({
    required this.presentedQuarkId,
    this.previousQuarkId,
    required this.onTrust,
    required this.onCancel,
    super.key,
  });

  /// The new Quark ID (`XXXX-XXXX-XXXX-XXXX`) the Quark presented.
  final String presentedQuarkId;

  /// The previous Quark ID pinned before Forget Quark ID, if known.
  final String? previousQuarkId;

  /// Called when the user confirms they trust [presentedQuarkId].
  final VoidCallback onTrust;

  /// Called when the user cancels.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ConfirmDeleteDialog(
      title: 'Review Quark ID',
      keyPrefix: 'review_identity',
      confirmLabel: 'Trust',
      destructive: false,
      onConfirm: onTrust,
      onCancel: onCancel,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(Errors.reviewQuarkIdPrompt),
          SizedBox(height: tokens.spacingSm),
          const Text('New Quark ID'),
          SelectableText(
            presentedQuarkId,
            key: const ValueKey('review_identity_new_id'),
          ),
          if (previousQuarkId != null) ...[
            SizedBox(height: tokens.spacingSm),
            const Text('Previous Quark ID'),
            SelectableText(
              previousQuarkId!,
              key: const ValueKey('review_identity_previous_id'),
            ),
          ],
        ],
      ),
    );
  }
}
