import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Chooses how long photos stay in To-Do (#978): the photos a phone backed up
/// or a Google Photos import brought in wait there for this long, then quietly
/// leave. Nothing is deleted; they stay in All photos. Pops with the days
/// chosen, `0` for "Until I remove them", or null when canceled.
///
/// Keys: [ReviewWindowPicker]'s `review_window_<days>` on each choice, and
/// `review_window_save` and `review_window_cancel` on the buttons.
class ReviewWindowDialog extends StatefulWidget {
  /// Creates the dialog starting at [days].
  const ReviewWindowDialog({required this.days, super.key});

  /// Shows the dialog over [days] and answers the window chosen, or null.
  static Future<int?> show(BuildContext context, {required int days}) =>
      showDialog<int>(
        context: context,
        builder: (_) => ReviewWindowDialog(days: days),
      );

  /// The window as it stands, in days; `0` for no limit.
  final int days;

  @override
  State<ReviewWindowDialog> createState() => _ReviewWindowDialogState();
}

class _ReviewWindowDialogState extends State<ReviewWindowDialog> {
  late int _days = widget.days;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return AlertDialog(
      title: const Text('How long photos stay in To-Do'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Photos your phone backs up, or that a Google Photos import '
              'brings in, wait in To-Do for you to look at. After this long '
              'they leave To-Do on their own. They are never deleted: they '
              'stay in All photos.',
              style: TextStyle(color: tokens.mutedForeground),
            ),
            SizedBox(height: tokens.spacingMd),
            ReviewWindowPicker(
              days: _days,
              onChanged: (days) => setState(() => _days = days ?? 0),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('review_window_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('review_window_save'),
          onPressed: () => Navigator.of(context).pop(_days),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
