import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Calm non-intrusive banner surfaced at the top of `ChatPage` when an
/// on-device message reminder comes due (#5500).
///
/// Carries zero message plaintext in storage or notifications; [channelLabel]
/// is resolved in memory on `ChatPage`, while **Open message** jumps directly
/// to the target channel and message and **Dismiss** clears the reminder.
///
/// Keys: `chat_due_reminder_banner` on the banner container,
/// `chat_due_reminder_open` on **Open message**, and
/// `chat_due_reminder_dismiss` on **Dismiss**.
class ChatDueReminderBanner extends StatelessWidget {
  /// Creates a due-reminder banner.
  const ChatDueReminderBanner({
    required this.onOpenMessage,
    required this.onDismiss,
    this.channelLabel,
    this.extraDueCount = 0,
    super.key,
  });

  /// Optional in-memory channel label (for example `"#family"` or `"Bob"`).
  final String? channelLabel;

  /// Number of additional due reminders waiting behind the oldest-due one.
  final int extraDueCount;

  /// Jumps to the target channel and message and completes this reminder.
  final VoidCallback onOpenMessage;

  /// Dismisses this due reminder without navigating.
  final VoidCallback onDismiss;

  static const _buttonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(
      Size(kMinInteractiveDimension, kMinInteractiveDimension),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final where = channelLabel != null && channelLabel!.isNotEmpty
        ? ' in $channelLabel'
        : '';
    final more = extraDueCount > 0 ? ' (+$extraDueCount more)' : '';
    final summary = 'You asked to come back to a message$where$more.';

    return DecoratedBox(
      key: const ValueKey('chat_due_reminder_banner'),
      decoration: BoxDecoration(
        color: tokens.primary.withValues(alpha: 0.1),
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  QuarkIcons.notifications_outlined,
                  size: 18,
                  color: tokens.primary,
                ),
                SizedBox(width: tokens.spacingSm),
                Flexible(
                  child: Text(
                    summary,
                    style: TextStyle(color: tokens.foreground),
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  key: const ValueKey('chat_due_reminder_open'),
                  style: _buttonStyle,
                  onPressed: onOpenMessage,
                  child: const Text('Open message'),
                ),
                TextButton(
                  key: const ValueKey('chat_due_reminder_dismiss'),
                  style: _buttonStyle,
                  onPressed: onDismiss,
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
