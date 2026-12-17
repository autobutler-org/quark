import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// The action bar at the foot of `CalendarEventDetails`: Delete, Close, Copy
/// and Edit, wrapping cleanly on narrow viewports and at 200% text scale
/// (#4823).
///
/// Key prefixes: `event_details_delete`, `event_details_close`,
/// `event_details_copy`, and `event_details_edit`.
class EventDetailsActions extends StatelessWidget {
  /// Creates the action bar.
  const EventDetailsActions({
    required this.onClose,
    this.onEdit,
    this.onCopy,
    this.onDelete,
    this.isBusy = false,
    this.error,
    super.key,
  });

  /// Called when Close is pressed.
  final VoidCallback onClose;

  /// Called when Edit is pressed; null hides the button.
  final VoidCallback? onEdit;

  /// Called when Copy is pressed; null hides the button.
  final VoidCallback? onCopy;

  /// Called when Delete is pressed; null hides the button.
  final VoidCallback? onDelete;

  /// Whether an action (such as delete) is in flight, disabling buttons.
  final bool isBusy;

  /// Caller-composed sentence about a failed action, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final busy = isBusy;
    final edit = onEdit;
    final copy = onCopy;
    final delete = onDelete;

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacingLg,
            tokens.spacingMd,
            tokens.spacingLg,
            tokens.spacingMd,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: [
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(fontSize: 13, color: tokens.error),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (delete != null)
                    TextButton.icon(
                      key: const ValueKey('event_details_delete'),
                      onPressed: busy ? null : delete,
                      style: TextButton.styleFrom(
                        foregroundColor: tokens.error,
                      ),
                      icon: busy
                          ? const QuarkLoader(size: 18)
                          : const Icon(QuarkIcons.delete_outline, size: 18),
                      label: const Text('Delete'),
                    ),
                  TextButton(
                    key: const ValueKey('event_details_close'),
                    onPressed: busy ? null : onClose,
                    child: const Text('Close'),
                  ),
                  if (copy != null)
                    OutlinedButton.icon(
                      key: const ValueKey('event_details_copy'),
                      onPressed: busy ? null : copy,
                      icon: const Icon(QuarkIcons.content_copy, size: 18),
                      label: const Text('Copy'),
                    ),
                  if (edit != null)
                    FilledButton.icon(
                      key: const ValueKey('event_details_edit'),
                      onPressed: busy ? null : edit,
                      icon: const Icon(QuarkIcons.edit_outlined, size: 18),
                      label: const Text('Edit'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
