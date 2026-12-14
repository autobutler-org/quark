import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'quark_retention_dialog.dart';

/// Asks before a chat conversation starts deleting messages after [days],
/// or deletes them sooner than it did: deleting is permanent, so it says
/// plainly what goes, for whom, and what it can't reach.
///
/// It reads that messages older than [days], the ones already there
/// included, are deleted for everyone, with their photos and files; that
/// this can't be undone; and that copies outside the conversation, on a
/// backup drive or saved by someone, are not touched. The confirm button is
/// drawn in the error color.
///
/// It does not close itself: [onConfirm] and [onCancel] fire, and the caller
/// pops it once the change is saved. While that request is out the caller
/// passes [isSubmitting], and a refusal comes back in as [error].
///
/// Key prefixes: `retention_warning_cancel` and `retention_warning_confirm`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => QuarkRetentionWarningDialog(
///     days: 30,
///     onConfirm: save,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class QuarkRetentionWarningDialog extends StatelessWidget {
  /// Creates the warning for deleting messages after [days].
  const QuarkRetentionWarningDialog({
    required this.days,
    required this.onConfirm,
    required this.onCancel,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// The period about to be set, in days.
  final int days;

  /// Called when the confirm button is tapped.
  final VoidCallback onConfirm;

  /// Called when the cancel button is tapped. Nothing has changed yet.
  final VoidCallback onCancel;

  /// Whether the change is being saved. Disables both buttons.
  final bool isSubmitting;

  /// A sentence saying why saving failed, composed by the caller.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final period = QuarkRetentionDialog.periodLabel(days);
    final points = [
      'Messages older than $period will be deleted for everyone here, '
          'including the ones already here.',
      'Photos and files sent with those messages are deleted too.',
      "This can't be undone.",
      "It can't reach copies kept somewhere else. A backup drive keeps what "
          'it already saved, and anything someone saved or copied out of the '
          'chat stays where they put it.',
    ];
    return AlertDialog(
      scrollable: true,
      title: Text('Delete messages after $period?'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final point in points)
              Padding(
                padding: EdgeInsets.only(bottom: tokens.spacingSm),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('•  '),
                    Expanded(child: Text(point)),
                  ],
                ),
              ),
            if (error != null)
              Text(error, style: TextStyle(color: tokens.error)),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('retention_warning_cancel'),
          onPressed: isSubmitting ? null : onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('retention_warning_confirm'),
          style: FilledButton.styleFrom(
            backgroundColor: tokens.error,
            foregroundColor: tokens.errorForeground,
          ),
          onPressed: isSubmitting ? null : onConfirm,
          child: isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Yes, delete older messages'),
        ),
      ],
    );
  }
}
