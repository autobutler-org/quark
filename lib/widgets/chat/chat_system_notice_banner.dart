import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Subtle latest-notice banner surfaced above the open channel's message list
/// when the channel has a recent local system notice (#3566, #5551).
///
/// Explicitly carries [QuarkChatSystemNoticeList.unencryptedBadgeText]
/// (`System notice · Not end-to-end encrypted`) so server-originated status
/// notices remain unmistakably distinct from end-to-end encrypted member
/// messages. Tapping the banner opens the **System notices** sheet.
///
/// Keys: `chat_system_notice_banner` on the tappable banner,
/// `chat_system_notice_banner_badge` on the unencrypted label, and
/// `chat_system_notice_banner_dismiss` on the dismiss button.
class ChatSystemNoticeBanner extends StatelessWidget {
  /// Creates a latest-notice banner for [notice].
  const ChatSystemNoticeBanner({
    required this.notice,
    required this.onOpen,
    this.onDismiss,
    super.key,
  });

  /// The newest active system notice in the open channel.
  final ChatSystemNoticeItem notice;

  /// Opens the channel's System notices sheet.
  final VoidCallback onOpen;

  /// Dismisses the banner until a newer system notice arrives.
  final VoidCallback? onDismiss;

  static IconData _iconFor(ChatSystemNoticeCategory category) =>
      switch (category) {
        ChatSystemNoticeCategory.backup => QuarkIcons.backup_outlined,
        ChatSystemNoticeCategory.updates => QuarkIcons.update,
        ChatSystemNoticeCategory.sharing => QuarkIcons.share_outlined,
        ChatSystemNoticeCategory.calendar => QuarkIcons.calendar_month_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onDismiss = this.onDismiss;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: const ValueKey('chat_system_notice_banner'),
              onTap: onOpen,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: kMinInteractiveDimension,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacingMd,
                    vertical: tokens.spacingXs,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _iconFor(notice.category),
                        size: 18,
                        color: tokens.primary,
                      ),
                      SizedBox(width: tokens.spacingSm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              notice.summary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: tokens.foreground,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              QuarkChatSystemNoticeList.unencryptedBadgeText,
                              key: const ValueKey(
                                'chat_system_notice_banner_badge',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: tokens.mutedForeground,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (onDismiss != null)
            IconButton(
              key: const ValueKey('chat_system_notice_banner_dismiss'),
              tooltip: 'Dismiss notice banner',
              icon: Icon(
                QuarkIcons.close,
                size: 18,
                color: tokens.mutedForeground,
              ),
              onPressed: onDismiss,
            ),
        ],
      ),
    );
  }
}
