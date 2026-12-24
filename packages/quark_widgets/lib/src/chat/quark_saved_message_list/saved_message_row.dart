import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/chat_saved_item.dart';
import '../../theme/quark_tokens.dart';
import '../chat_preview_text.dart';
import '../quark_message_list/chat_day_separator.dart';
import '../quark_saved_message_list.dart';

/// One message in a `QuarkSavedMessageList`: its line, or the list's
/// `waitingText` while it can't be shown, over where it was posted and the
/// day it was sent. A tap fires [onTap], and with [onRemove] a button at
/// the end takes it off the list.
///
/// A part of `QuarkSavedMessageList`, tested through it. Its keys are the
/// list's `saved_row_<messageId>` and `saved_remove_<messageId>`.
class SavedMessageRow extends StatelessWidget {
  /// Creates the row for [item].
  const SavedMessageRow({
    required this.item,
    required this.onTap,
    this.onRemove,
    this.householdEmoji = const {},
    super.key,
  });

  /// The saved message.
  final ChatSavedItem item;

  /// Goes to the message where it was posted.
  final VoidCallback onTap;

  /// Takes the message off the list. Null leaves the button out.
  final VoidCallback? onRemove;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// the message's line.
  final Map<String, ImageProvider> householdEmoji;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final line = item.line;
    final onRemove = this.onRemove;
    return ListTile(
      leading: Icon(QuarkIcons.saved_message_filled, color: tokens.primary),
      title: ChatPreviewText(
        line ?? QuarkSavedMessageList.waitingText,
        maxLines: 2,
        householdEmoji: householdEmoji,
        style: TextStyle(
          color: line == null ? tokens.mutedForeground : tokens.foreground,
          fontStyle: line == null ? FontStyle.italic : null,
        ),
      ),
      subtitle: Text(
        '${item.channelName} · ${ChatDaySeparator.labelFor(item.sentAt)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: tokens.mutedForeground),
      ),
      trailing: onRemove == null
          ? null
          : IconButton(
              key: ValueKey('saved_remove_${item.messageId}'),
              tooltip: QuarkSavedMessageList.removeTooltip,
              icon: Icon(QuarkIcons.close, color: tokens.mutedForeground),
              onPressed: onRemove,
            ),
      onTap: onTap,
    );
  }
}
