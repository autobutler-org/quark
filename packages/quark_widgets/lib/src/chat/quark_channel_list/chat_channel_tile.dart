import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../calendar/calendar_labels.dart';
import '../../models/chat_channel_item.dart';
import '../../models/chat_permission_preset.dart';
import '../../theme/quark_tokens.dart';
import '../chat_preview_text.dart';
import '../quark_message_list/chat_message_row.dart';
import '../quark_presence_badge.dart';
import '../quark_room_people.dart';
import 'chat_unread_pill.dart';

/// One channel in a `QuarkChannelList`: its name after a `#`, or after a
/// person for a [ChatChannelItem.isDirect] conversation, highlighted
/// when open, with a lock when it is private and, when it has
/// [ChatChannelItem.permissions], what the signed-in account may do there as
/// a preset or Custom. A channel with a [ChatChannelItem.unreadCount] above
/// zero draws its name in bold and the count in a pill at its end, `99+`
/// above 99. One with a [ChatChannelItem.mentionCount] above zero has a
/// second pill before it, reading `@` and how many of them mention the
/// signed-in account. A direct message whose [ChatChannelItem.isOnline] is
/// set gets a [QuarkPresenceBadge] on its person.
///
/// A channel with a [ChatChannelItem.preview] shows it under the name, on
/// one line, in place of what the account may do there (#4675). One with a
/// [ChatChannelItem.lastActivity] shows when, as [activityLabel] words it,
/// at the end of the row above its pills. One with [ChatChannelItem.roomPeople]
/// shows them under all that, as a [QuarkRoomPeople] (#5939).
///
/// A part of `QuarkChannelList`, tested through it. Keys: `channel_tile_<id>`
/// on the row, `channel_unread_<id>` on its unread count,
/// `channel_mention_<id>` on its unread mentions, `channel_online_<id>`
/// on a direct message's online badge, `channel_preview_<id>` on its
/// newest message's text, `channel_time_<id>` on when it was posted and
/// `channel_room_<id>` on who is in its voice room.
class ChatChannelTile extends StatelessWidget {
  /// Creates the tile for [channel].
  const ChatChannelTile({
    required this.channel,
    this.isSelected = false,
    this.onSelect,
    this.householdEmoji = const {},
    this.avatarBuilder,
    super.key,
  });

  /// The channel this tile shows.
  final ChatChannelItem channel;

  /// Whether it is the open channel.
  final bool isSelected;

  /// Called with the channel's id when tapped. Null makes the tile inert.
  final ValueChanged<String>? onSelect;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// the preview.
  final Map<String, ImageProvider> householdEmoji;

  /// Builds the picture of someone in the voice room from their id at a
  /// diameter; null draws their initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// When [at] was, as the row's end says it on [now]'s day: `HH:mm` the
  /// same day, `Yesterday`, the weekday within a week, `Dec 3` within the
  /// year, and `Dec 3, 2025` before it.
  static String activityLabel(DateTime at, DateTime now) {
    final day = DateTime(at.year, at.month, at.day);
    final today = DateTime(now.year, now.month, now.day);
    // Rounded, so a day that gains or loses an hour still counts as one.
    final days = (today.difference(day).inHours / 24).round();
    final date = '${CalendarLabels.monthShort(at.month)} ${at.day}';
    return switch (days) {
      <= 0 => ChatMessageRow.timeOf(at),
      1 => 'Yesterday',
      < 7 => CalendarLabels.weekdayShort(at.weekday),
      _ when at.year == now.year => date,
      _ => '$date, ${at.year}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onSelect = this.onSelect;
    final permissions = channel.permissions;
    final hasUnread = channel.unreadCount > 0;
    final preview = channel.preview;
    final lastActivity = channel.lastActivity;
    final muted = TextStyle(color: tokens.mutedForeground, fontSize: 12);
    final lock = Tooltip(
      message: 'Private channel',
      child: Icon(
        QuarkIcons.lock_outline,
        size: 16,
        color: tokens.mutedForeground,
      ),
    );
    final trailing = [
      if (channel.mentionCount > 0)
        ChatUnreadPill(
          key: ValueKey('channel_mention_${channel.id}'),
          count: channel.mentionCount,
          isMention: true,
        ),
      if (channel.unreadCount > 0)
        ChatUnreadPill(
          key: ValueKey('channel_unread_${channel.id}'),
          count: channel.unreadCount,
        ),
      if (channel.isPrivate) lock,
    ];
    final glyph = Icon(
      channel.isDirect ? QuarkIcons.person_outline : QuarkIcons.tag,
      size: 18,
    );
    final Widget? line = preview != null
        ? ChatPreviewText(
            preview,
            key: ValueKey('channel_preview_${channel.id}'),
            householdEmoji: householdEmoji,
            style: muted,
          )
        : permissions == null
        ? null
        : Text(
            ChatPermissionPreset.labelOf(permissions),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted,
          );
    return ListTile(
      key: ValueKey('channel_tile_${channel.id}'),
      dense: true,
      selected: isSelected,
      selectedColor: tokens.primary,
      selectedTileColor: tokens.primary.withValues(alpha: 0.12),
      iconColor: tokens.secondaryForeground,
      textColor: tokens.foreground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      leading: channel.isDirect && channel.isOnline
          ? QuarkPresenceBadge(
              key: ValueKey('channel_online_${channel.id}'),
              dotSize: 8,
              child: glyph,
            )
          : glyph,
      minLeadingWidth: 0,
      title: Text(
        channel.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: hasUnread ? const TextStyle(fontWeight: FontWeight.w700) : null,
      ),
      subtitle: channel.roomPeople.isEmpty
          ? line
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: tokens.spacingXs,
              children: [
                ?line,
                QuarkRoomPeople(
                  key: ValueKey('channel_room_${channel.id}'),
                  people: channel.roomPeople,
                  size: 20,
                  avatarBuilder: avatarBuilder,
                ),
              ],
            ),
      trailing: trailing.isEmpty && lastActivity == null
          ? null
          // A tile caps its trailing at 48 however large the text is, so
          // past that the time and the counts shrink to fit it.
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: tokens.spacingXs,
                children: [
                  if (lastActivity != null)
                    Text(
                      activityLabel(lastActivity, DateTime.now()),
                      key: ValueKey('channel_time_${channel.id}'),
                      style: muted,
                    ),
                  if (trailing.isNotEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: tokens.spacingSm,
                      children: trailing,
                    ),
                ],
              ),
            ),
      onTap: onSelect == null ? null : () => onSelect(channel.id),
    );
  }
}
