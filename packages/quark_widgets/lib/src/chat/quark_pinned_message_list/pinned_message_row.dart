import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/chat_pinned_item.dart';
import '../../theme/quark_tokens.dart';
import '../chat_preview_text.dart';
import '../quark_message_list/chat_day_separator.dart';
import '../quark_pinned_message_list.dart';

/// One pinned message row in `QuarkPinnedMessageList`: author and send date,
/// decrypted preview (or `waitingText` when waiting for the channel key),
/// `"Pinned by <name>"` attribution, tap to jump to the original message, and
/// an optional unpin button when the caller may pin in the channel.
///
/// A part of `QuarkPinnedMessageList`, tested through it. Keys:
/// `pinned_row_<messageId>` on the row and `pinned_unpin_<messageId>` on its
/// unpin button.
class PinnedMessageRow extends StatelessWidget {
  /// Creates the row for [item].
  const PinnedMessageRow({
    required this.item,
    required this.onTap,
    this.onUnpin,
    this.householdEmoji = const {},
    super.key,
  });

  /// The pinned message to render.
  final ChatPinnedItem item;

  /// Jumps to the original message in the channel timeline.
  final VoidCallback onTap;

  /// Unpins the message from the channel; null hides the unpin button.
  final VoidCallback? onUnpin;

  /// The household's custom emoji by name (#5366), drawn inline in [item.line].
  final Map<String, ImageProvider> householdEmoji;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final line = item.line;
    final waiting = item.waitingForKey || line == null;
    final pinner = item.pinnedByName;
    final pinnedSubtitle = pinner == null || pinner.isEmpty
        ? 'Pinned ${ChatDaySeparator.labelFor(item.pinnedAt)}'
        : 'Pinned by $pinner';
    final onUnpin = this.onUnpin;

    return ListTile(
      leading: Icon(
        QuarkIcons.pinned_message_filled,
        color: tokens.primary,
        size: 20,
      ),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${item.authorName} · ${ChatDaySeparator.labelFor(item.sentAt)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: tokens.secondaryForeground,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spacingXs / 2),
          ChatPreviewText(
            waiting ? QuarkPinnedMessageList.waitingText : line,
            maxLines: 3,
            householdEmoji: householdEmoji,
            style: TextStyle(
              color: waiting ? tokens.mutedForeground : tokens.foreground,
              fontStyle: waiting ? FontStyle.italic : null,
            ),
          ),
        ],
      ),
      subtitle: Padding(
        padding: EdgeInsets.only(top: tokens.spacingXs / 2),
        child: Text(
          pinnedSubtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
        ),
      ),
      trailing: onUnpin == null
          ? null
          : IconButton(
              key: ValueKey('pinned_unpin_${item.messageId}'),
              tooltip: QuarkPinnedMessageList.unpinTooltip,
              icon: Icon(QuarkIcons.close, color: tokens.mutedForeground),
              onPressed: onUnpin,
            ),
      onTap: onTap,
    );
  }
}
