import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/chat_system_notice_item.dart';
import '../../theme/quark_tokens.dart';
import '../quark_chat_system_notice_list.dart';

/// One server-originated system notice card inside `QuarkChatSystemNoticeList`
/// (#3566, #5551): category icon and label, formatted timestamp, plain summary,
/// and an explicit `System notice · Not end-to-end encrypted` caption so it is
/// never mistaken for an end-to-end encrypted member message.
///
/// Keys: `system_notice_row_<id>` on the card (assigned by the parent list) and
/// `system_notice_badge_<id>` on the unencrypted system-notice caption.
class SystemNoticeRow extends StatelessWidget {
  /// Creates a card row for [item].
  const SystemNoticeRow({required this.item, super.key});

  /// The system notice to display.
  final ChatSystemNoticeItem item;

  /// Returns the semantic icon for [category].
  static IconData iconForCategory(ChatSystemNoticeCategory category) =>
      switch (category) {
        ChatSystemNoticeCategory.backup => QuarkIcons.backup_outlined,
        ChatSystemNoticeCategory.updates => QuarkIcons.update,
        ChatSystemNoticeCategory.sharing => QuarkIcons.share_outlined,
        ChatSystemNoticeCategory.calendar => QuarkIcons.calendar_month_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.card,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          border: Border.all(color: tokens.border),
        ),
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingSm + tokens.spacingXs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    iconForCategory(item.category),
                    size: 18,
                    color: tokens.primary,
                  ),
                  SizedBox(width: tokens.spacingSm),
                  Expanded(
                    child: Text(
                      item.category.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tokens.foreground,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  SizedBox(width: tokens.spacingSm),
                  Text(
                    item.formattedTime,
                    style: TextStyle(
                      color: tokens.mutedForeground,
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacingXs),
              Text(
                item.summary,
                style: TextStyle(color: tokens.foreground, fontSize: 14),
              ),
              SizedBox(height: tokens.spacingSm),
              Row(
                key: ValueKey('system_notice_badge_${item.id}'),
                children: [
                  Icon(
                    QuarkIcons.lock_open,
                    size: 13,
                    color: tokens.mutedForeground,
                  ),
                  SizedBox(width: tokens.spacingXs),
                  Expanded(
                    child: Text(
                      QuarkChatSystemNoticeList.unencryptedBadgeText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tokens.mutedForeground,
                        fontSize: 12,
                      ),
                    ),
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
