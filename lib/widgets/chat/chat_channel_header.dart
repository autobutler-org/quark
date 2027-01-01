import 'package:material_ui/material_ui.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/widgets/chat/chat_alert_level_menu_item.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The open channel's name, and its topic when it has one, above its
/// messages, with its settings beside them (#2422).
///
/// The settings button opens a menu of the actions whose callbacks are set:
/// edit the name and topic and members, then, under a divider so they are
/// hard to hit by mistake, leave and delete for everyone in the error color
/// (#2498). With none set, as for a reader in `general`, there is no button.
///
/// A private channel carries a lock whose tooltip says what that means
/// (#2501). A direct message, [isDirect], is named for the other people,
/// without the `#` (#3257) or the lock, whose tooltip speaks of Members it
/// doesn't have (#2423).
///
/// An anonymous channel, [isAnonymous], carries a crossed-out eye whose
/// tooltip says its members see each other only by alias (#2949).
///
/// Under the name, [memberCount] says how many people are in the channel
/// (#4232), before the topic. When the channel deletes its messages after
/// [retentionDays] (#4361), a line under that says so to every member, and
/// [onRetention], for whoever may change it, puts **Auto-delete messages** in
/// the menu.
///
/// [onAlertLevel] puts **Alerts** in the menu, with **All messages**,
/// **Mentions only** and **Muted** under it and [alertLevel] ticked (#2427,
/// #5629): which messages this account's phones alert for. A direct message
/// has no **Mentions only**.
///
/// Below [actionsWidth], as on a phone, only the voice room's button stays in
/// the bar beside the menu, which holds the rest with their names (#5985). The
/// widths below are for a wider header.
///
/// With [onSearch] set, a search button sits before the settings (#2429),
/// with [onNotices] a button (badged with [noticeCount] when > 0) opens
/// the channel's local system notices (#5551),
/// with [onResources] a button (badged with [resourceCount] when > 0) opens
/// the channel's standing resources (#5538), with [onPins] a button (badged
/// with [pinCount] when > 0) opens the channel's pinned messages (#5498), and
/// with [onBranches] a button that lists the side conversations before that
/// (#4351).
///
/// With [roomButton] set, the channel's voice room is before all of those
/// (#5939): who is in it, which opens [onRoomPeople], then the button. Below
/// [roomPeopleWidth] the people are an item of the settings menu instead, and
/// the resources and notices fold into it below [roomBarWidth]. Where the room
/// can't be joined, [roomNotice] says why instead of the button.
///
/// Keys: `chat_channel_room_people` on who is in the voice room, in the bar or
/// the menu; `chat_channel_member_count` on the member count;
/// `chat_channel_branches` on the side conversations button;
/// `chat_channel_pins` and `chat_channel_pins_badge` on the pinned messages
/// button; `chat_channel_resources` and `chat_channel_resources_badge` on the
/// channel resources button; `chat_channel_notices` and
/// `chat_channel_notices_badge` on the system notices button or menu item;
/// `chat_channel_search` on the search button;
/// `chat_channel_settings` and `chat_channel_settings_badge` on the settings or
/// compact More button; `chat_channel_private` on
/// the lock; `chat_channel_anonymous` on the anonymous mark;
/// `chat_channel_retention_notice` on the auto-delete line;
/// `chat_channel_member_list` on **Members** when it lists them;
/// `chat_channel_edit`, `chat_channel_retention`, `chat_channel_members`, `chat_channel_add_people`,
/// `chat_channel_alerts` on the heading of the alert levels, whose items
/// [ChatAlertLevelMenuItem] keys, `chat_channel_menu_divider`, `chat_channel_leave` and
/// `chat_channel_delete` on the menu's items.
class ChatChannelHeader extends StatelessWidget {
  /// Creates the header for channel [name].
  const ChatChannelHeader({
    required this.name,
    this.topic = '',
    this.isPrivate = false,
    this.isDirect = false,
    this.isAnonymous = false,
    this.memberCount,
    this.retentionDays = 0,
    this.pinCount = 0,
    this.onPins,
    this.resourceCount = 0,
    this.onResources,
    this.noticeCount = 0,
    this.onNotices,
    this.onBranches,
    this.onSearch,
    this.onEdit,
    this.onRetention,
    this.onMembers,
    this.onMemberList,
    this.onAddPeople,
    this.alertLevel = ChatAlertLevel.all,
    this.onAlertLevel,
    this.onDelete,
    this.onLeave,
    this.roomButton,
    this.roomNotice,
    this.roomPeople = const [],
    this.roomAvatarBuilder,
    this.onRoomPeople,
    super.key,
  });

  /// The channel's name, shown after `#`, or the other person's name when
  /// [isDirect].
  final String name;

  /// Whether this is a private conversation with one person, which drops
  /// the `#`.
  final bool isDirect;

  /// What the lock beside a private channel's name says.
  static const privateTooltip =
      'Private: only its members can see it. Add people from Members.';

  /// What the mark beside an anonymous channel's name says.
  static const anonymousTooltip =
      'Anonymous: members see each other only by an alias. Admins and '
      'people who manage members can see who is who.';

  /// Whether the channel's members see each other only by alias.
  final bool isAnonymous;

  /// How many people are in the channel; null or 0 shows nothing.
  final int? memberCount;

  /// How many days a message stays before it is deleted for everyone; 0,
  /// keeping messages forever, shows nothing.
  final int retentionDays;

  /// What the channel is for; empty shows nothing.
  final String topic;

  /// Whether only the channel's members can see it, marked with a lock.
  final bool isPrivate;

  /// How many live pinned messages the channel holds; > 0 badges the pinned
  /// button (#5498).
  final int pinCount;

  /// Opens the channel's pinned messages sheet; null leaves the button out.
  final VoidCallback? onPins;

  /// How many standing resources the channel holds; > 0 badges the resources
  /// button (#5538).
  final int resourceCount;

  /// Opens the channel's standing resources sheet; null leaves the button out.
  final VoidCallback? onResources;

  /// How many local system notices the channel holds; > 0 badges the notices
  /// button (#5551).
  final int noticeCount;

  /// Opens the channel's local system notices sheet; null leaves the action out.
  final VoidCallback? onNotices;

  /// Lists the channel's side conversations; null leaves the button out.
  final VoidCallback? onBranches;

  /// Opens or closes the search of this channel's messages; null leaves the
  /// button out.
  final VoidCallback? onSearch;

  /// Opens the name and topic editor; null leaves it out of the menu.
  final VoidCallback? onEdit;

  /// Opens the auto-delete picker; null leaves it out of the menu.
  final VoidCallback? onRetention;

  /// Opens the members sheet; null leaves it out.
  final VoidCallback? onMembers;

  /// Shows who is in the channel, from **Members** in the menu, which then
  /// stands for [onMembers] too; null where a button beside the header does.
  final VoidCallback? onMemberList;

  /// Opens the picker that adds people to a direct message by starting a
  /// new one with them (#2423); null leaves it out.
  final VoidCallback? onAddPeople;

  /// Which of the channel's messages alert this account.
  final ChatAlertLevel alertLevel;

  /// Chooses another [alertLevel]; null leaves the choice out of the menu.
  final ValueChanged<ChatAlertLevel>? onAlertLevel;

  /// Asks to delete the channel; null leaves it out.
  final VoidCallback? onDelete;

  /// Asks to leave the channel; null leaves it out.
  final VoidCallback? onLeave;

  /// Joins and leaves the channel's voice room; null in a channel without
  /// one, which shows nothing of it.
  final Widget? roomButton;

  /// Why the channel's voice room can't be joined from here, as a line under
  /// the header in place of [roomButton] (#5940).
  final String? roomNotice;

  /// Who is in the voice room.
  final List<ChatRoomPersonItem> roomPeople;

  /// Builds the picture of someone in [roomPeople] from their id.
  final Widget Function(BuildContext context, String id, double size)?
  roomAvatarBuilder;

  /// Lists [roomPeople]; needed whenever [roomButton] or [roomNotice] is set.
  final VoidCallback? onRoomPeople;

  /// The narrowest header that shows [roomPeople] in the bar.
  static const double roomPeopleWidth = 540;

  /// The narrowest header that keeps the side conversations, pins and search
  /// in the bar. Below it they are in the menu, so the name has room (#5985).
  static const double actionsWidth = 540;

  /// The narrowest header with a [roomButton] that keeps the resources and
  /// notices in the bar.
  static const double roomBarWidth = 640;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final hasRoom = roomButton != null;
        final compact = width < (hasRoom ? roomBarWidth : actionsWidth);
        final showNoticesInBar =
            width >= (hasRoom ? roomBarWidth : actionsWidth);
        final row = _buildRow(
          context,
          compact: compact,
          showNoticesInBar: showNoticesInBar,
          showPeopleInBar: width >= roomPeopleWidth,
          showActionsInBar: width >= actionsWidth,
        );
        final notice = roomNotice;
        if (notice == null) return row;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row,
            QuarkRoomNotice(message: notice),
          ],
        );
      },
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required bool compact,
    required bool showNoticesInBar,
    required bool showPeopleInBar,
    required bool showActionsInBar,
  }) {
    final tokens = QuarkTokens.of(context);
    final count = memberCount ?? 0;
    final subtitle = TextStyle(color: tokens.mutedForeground, fontSize: 12);
    final hasRoomPeople =
        (roomButton != null || roomNotice != null) && roomPeople.isNotEmpty;
    final routine = [
      if (hasRoomPeople && !showPeopleInBar)
        MenuItemButton(
          key: const ValueKey('chat_channel_room_people'),
          onPressed: onRoomPeople,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.headphones),
            label: Text('In voice (${roomPeople.length})'),
          ),
        ),
      if (!showActionsInBar) ...[
        if (onSearch case final onSearch?)
          MenuItemButton(
            key: const ValueKey('chat_channel_search'),
            onPressed: onSearch,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.search),
              label: const Text('Search messages'),
            ),
          ),
        if (onPins case final onPins?)
          MenuItemButton(
            key: const ValueKey('chat_channel_pins'),
            onPressed: onPins,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.pinned_message),
              label: Text(
                pinCount > 0
                    ? 'Pinned messages ($pinCount)'
                    : 'Pinned messages',
              ),
            ),
          ),
        if (onBranches case final onBranches?)
          MenuItemButton(
            key: const ValueKey('chat_channel_branches'),
            onPressed: onBranches,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.side_conversation),
              label: const Text('Side conversations'),
            ),
          ),
      ],
      if (onMemberList case final onMemberList?)
        MenuItemButton(
          key: const ValueKey('chat_channel_member_list'),
          onPressed: onMemberList,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.group_outlined),
            label: const Text('Members'),
          ),
        ),
      if (compact)
        if (onResources case final onResources?)
          MenuItemButton(
            key: const ValueKey('chat_channel_resources'),
            onPressed: onResources,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.link),
              label: Text(
                resourceCount > 0
                    ? 'Channel resources ($resourceCount)'
                    : 'Channel resources',
              ),
            ),
          ),
      if (!showNoticesInBar)
        if (onNotices case final onNotices?)
          MenuItemButton(
            key: const ValueKey('chat_channel_notices'),
            onPressed: onNotices,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.notifications_outlined),
              label: Text(
                noticeCount > 0
                    ? 'System notices ($noticeCount)'
                    : 'System notices',
              ),
            ),
          ),
      if (onEdit case final onEdit?)
        MenuItemButton(
          key: const ValueKey('chat_channel_edit'),
          onPressed: onEdit,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.edit_outlined),
            label: const Text('Edit name and topic'),
          ),
        ),
      if (onRetention case final onRetention?)
        MenuItemButton(
          key: const ValueKey('chat_channel_retention'),
          onPressed: onRetention,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.schedule_rounded),
            label: const Text('Auto-delete messages'),
          ),
        ),
      // The member list has a way in to managing them.
      if (onMemberList == null)
        if (onMembers case final onMembers?)
          MenuItemButton(
            key: const ValueKey('chat_channel_members'),
            onPressed: onMembers,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.group_outlined),
              label: const Text('Members'),
            ),
          ),
      if (onAddPeople case final onAddPeople?)
        MenuItemButton(
          key: const ValueKey('chat_channel_add_people'),
          onPressed: onAddPeople,
          child: quarkMenuLabel(
            leading: const Icon(QuarkIcons.person_add_outlined),
            label: const Text('Add people'),
          ),
        ),
      if (onAlertLevel case final onAlertLevel?) ...[
        // Never enabled: it only names the choices under it.
        MenuItemButton(
          key: const ValueKey('chat_channel_alerts'),
          child: quarkMenuLabel(
            leading: Icon(
              alertLevel == ChatAlertLevel.muted
                  ? QuarkIcons.notifications_off_outlined
                  : QuarkIcons.notifications_outlined,
            ),
            label: const Text('Alerts'),
          ),
        ),
        for (final level in ChatAlertLevel.values)
          if (!isDirect || level != ChatAlertLevel.mentions)
            ChatAlertLevelMenuItem(
              level: level,
              isSelected: level == alertLevel,
              onPressed: () => onAlertLevel(level),
            ),
      ],
    ];
    final danger = TextStyle(color: tokens.error);
    final destructive = [
      if (onLeave case final onLeave?)
        MenuItemButton(
          key: const ValueKey('chat_channel_leave'),
          onPressed: onLeave,
          child: quarkMenuLabel(
            leading: Icon(QuarkIcons.logout, color: tokens.error),
            label: Text('Leave channel', style: danger),
          ),
        ),
      if (onDelete case final onDelete?)
        MenuItemButton(
          key: const ValueKey('chat_channel_delete'),
          onPressed: onDelete,
          child: quarkMenuLabel(
            leading: Icon(QuarkIcons.delete_outline, color: tokens.error),
            label: Text('Delete channel for everyone', style: danger),
          ),
        ),
    ];
    final items = [
      ...routine,
      if (routine.isNotEmpty && destructive.isNotEmpty)
        const Divider(key: ValueKey('chat_channel_menu_divider')),
      ...destructive,
    ];
    final hasFoldedCounts =
        (!showActionsInBar && onPins != null && pinCount > 0) ||
        (compact && onResources != null && resourceCount > 0) ||
        (!showNoticesInBar && onNotices != null && noticeCount > 0);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      isDirect ? name : '# $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (isPrivate && !isDirect) ...[
                    SizedBox(width: tokens.spacingXs),
                    Tooltip(
                      key: const ValueKey('chat_channel_private'),
                      message: privateTooltip,
                      child: Icon(
                        QuarkIcons.lock_outline,
                        size: 14,
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ],
                  if (isAnonymous) ...[
                    SizedBox(width: tokens.spacingXs),
                    Tooltip(
                      key: const ValueKey('chat_channel_anonymous'),
                      message: anonymousTooltip,
                      child: Icon(
                        QuarkIcons.visibility_off,
                        size: 14,
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ],
                ],
              ),
              if (count > 0 || topic.isNotEmpty)
                Row(
                  children: [
                    if (count > 0)
                      Flexible(
                        child: Text(
                          count == 1 ? '1 member' : '$count members',
                          key: const ValueKey('chat_channel_member_count'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: subtitle,
                        ),
                      ),
                    if (count > 0 && topic.isNotEmpty)
                      Text(' · ', style: subtitle),
                    if (topic.isNotEmpty)
                      Flexible(
                        child: Text(
                          topic,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: subtitle,
                        ),
                      ),
                  ],
                ),
              if (retentionDays > 0)
                Row(
                  key: const ValueKey('chat_channel_retention_notice'),
                  children: [
                    Icon(
                      QuarkIcons.schedule_rounded,
                      size: 12,
                      color: tokens.mutedForeground,
                    ),
                    SizedBox(width: tokens.spacingXs),
                    Flexible(
                      child: Text(
                        QuarkRetentionDialog.notice(retentionDays),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: subtitle,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        if (hasRoomPeople && showPeopleInBar)
          Tooltip(
            message: 'Who is in voice',
            excludeFromSemantics: true,
            child: Semantics(
              button: true,
              child: QuarkTappable(
                key: const ValueKey('chat_channel_room_people'),
                onTap: onRoomPeople,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                    minWidth: kMinInteractiveDimension,
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: QuarkRoomPeople(
                      people: roomPeople,
                      avatarBuilder: roomAvatarBuilder,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ?roomButton,
        if (showActionsInBar)
          if (onBranches case final onBranches?)
            QuarkBarIconButton(
              key: const ValueKey('chat_channel_branches'),
              icon: QuarkIcons.side_conversation,
              tooltip: 'Side conversations',
              onPressed: onBranches,
            ),
        if (showActionsInBar)
          if (onPins case final onPins?)
            QuarkBarIconButton(
              key: const ValueKey('chat_channel_pins'),
              icon: pinCount > 0
                  ? QuarkIcons.pinned_message_filled
                  : QuarkIcons.pinned_message,
              tooltip: pinCount > 0
                  ? (pinCount == 1
                        ? 'Pinned messages (1)'
                        : 'Pinned messages ($pinCount)')
                  : 'Pinned messages',
              onPressed: onPins,
              badge: pinCount > 0
                  ? Badge(
                      key: const ValueKey('chat_channel_pins_badge'),
                      label: Text(
                        '$pinCount',
                        style: const TextStyle(
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      backgroundColor: tokens.primary,
                      textColor: tokens.primaryForeground,
                    )
                  : null,
            ),
        if (!compact)
          if (onResources case final onResources?)
            QuarkBarIconButton(
              key: const ValueKey('chat_channel_resources'),
              icon: QuarkIcons.link,
              tooltip: resourceCount > 0
                  ? (resourceCount == 1
                        ? 'Channel resources (1)'
                        : 'Channel resources ($resourceCount)')
                  : 'Channel resources',
              onPressed: onResources,
              badge: resourceCount > 0
                  ? Badge(
                      key: const ValueKey('chat_channel_resources_badge'),
                      label: Text(
                        '$resourceCount',
                        style: const TextStyle(
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      backgroundColor: tokens.primary,
                      textColor: tokens.primaryForeground,
                    )
                  : null,
            ),
        if (showNoticesInBar)
          if (onNotices case final onNotices?)
            QuarkBarIconButton(
              key: const ValueKey('chat_channel_notices'),
              icon: QuarkIcons.notifications_outlined,
              tooltip: noticeCount > 0
                  ? (noticeCount == 1
                        ? 'System notices (1)'
                        : 'System notices ($noticeCount)')
                  : 'System notices',
              onPressed: onNotices,
              badge: noticeCount > 0
                  ? Badge(
                      key: const ValueKey('chat_channel_notices_badge'),
                      label: Text(
                        '$noticeCount',
                        style: const TextStyle(
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      backgroundColor: tokens.primary,
                      textColor: tokens.primaryForeground,
                    )
                  : null,
            ),
        if (showActionsInBar)
          if (onSearch case final onSearch?)
            QuarkBarIconButton(
              key: const ValueKey('chat_channel_search'),
              icon: QuarkIcons.search,
              tooltip: 'Search messages',
              onPressed: onSearch,
            ),
        if (items.isNotEmpty)
          QuarkBarMenuButton(
            buttonKey: const ValueKey('chat_channel_settings'),
            icon: showActionsInBar
                ? QuarkIcons.settings_outlined
                : QuarkIcons.more_vert,
            tooltip: showActionsInBar ? 'Channel settings' : 'More',
            badge: hasFoldedCounts
                ? Badge(
                    key: const ValueKey('chat_channel_settings_badge'),
                    smallSize: 8,
                    backgroundColor: tokens.primary,
                  )
                : null,
            menuChildren: items,
          ),
      ],
    );
  }
}
