import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_tappable.dart';
import '../../models/chat_channel_area_item.dart';
import '../../theme/quark_tokens.dart';
import 'chat_unread_pill.dart';

/// A collapsible household area header in `QuarkChannelList` (#3560).
///
/// Draws a chevron and a semibold label using [QuarkTokens] alone, plus
/// unread/mention pills while [area.isCollapsed] so folded areas still surface
/// new non-muted activity.
///
/// Keys: `chat_area_header_<id>`, `chat_area_unread_<id>`, and
/// `chat_area_mention_<id>`.
class ChatChannelAreaHeader extends StatelessWidget {
  /// Creates the collapsible section header for [area].
  const ChatChannelAreaHeader({
    required this.area,
    required this.unreadCount,
    required this.mentionCount,
    this.onToggle,
    super.key,
  });

  /// The area this header represents.
  final ChatChannelAreaItem area;

  /// Unread messages across non-muted channels in [area], shown when
  /// collapsed.
  final int unreadCount;

  /// Unread mentions across non-muted channels in [area], shown when
  /// collapsed.
  final int mentionCount;

  /// Called with [area.id] when tapped or activated by keyboard.
  final ValueChanged<String>? onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onToggle = this.onToggle;
    final showBadges =
        area.isCollapsed && (unreadCount > 0 || mentionCount > 0);

    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingSm),
      child: Semantics(
        button: onToggle != null,
        toggled: !area.isCollapsed,
        label: '${area.name}, ${area.isCollapsed ? 'collapsed' : 'expanded'}',
        child: QuarkTappable(
          key: ValueKey('chat_area_header_${area.id}'),
          onTap: onToggle == null ? null : () => onToggle(area.id),
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingSm,
                vertical: tokens.spacingXs,
              ),
              child: Row(
                spacing: tokens.spacingXs,
                children: [
                  Icon(
                    area.isCollapsed
                        ? QuarkIcons.chevron_right
                        : QuarkIcons.expand_more,
                    size: 16,
                    color: showBadges
                        ? tokens.foreground
                        : tokens.mutedForeground,
                  ),
                  Expanded(
                    child: Text(
                      area.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: showBadges
                            ? tokens.foreground
                            : tokens.mutedForeground,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  if (area.isCollapsed && mentionCount > 0)
                    ChatUnreadPill(
                      key: ValueKey('chat_area_mention_${area.id}'),
                      count: mentionCount,
                      isMention: true,
                    ),
                  if (area.isCollapsed && unreadCount > 0)
                    ChatUnreadPill(
                      key: ValueKey('chat_area_unread_${area.id}'),
                      count: unreadCount,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
