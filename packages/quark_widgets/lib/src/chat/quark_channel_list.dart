import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/chat_channel_area_item.dart';
import '../models/chat_channel_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_channel_list/chat_channel_area_header.dart';
import 'quark_channel_list/chat_channel_list_heading.dart';
import 'quark_channel_list/chat_channel_tile.dart';

/// A chat server's channels under the server's name, grouped into optional
/// collapsible household [areas] (#3560) with ungrouped channels (`general`
/// first) always at the top, the open one highlighted, the private ones marked
/// with a lock, and each one with a [ChatChannelItem.unreadCount] above zero
/// in bold with the count in a pill at its end (`99+` above 99), after an `@`
/// pill counting the ones that mention the signed-in account when
/// [ChatChannelItem.mentionCount] is above zero. [directMessages], the
/// conversations named for their people (#2423), follow under "Direct
/// messages", one with someone online in it ([ChatChannelItem.isOnline],
/// #4636) marked with a dot and the label "Online", and [otherChannels], the
/// ones an admin manages without being in them, under their own heading.
///
/// Which channel is open is the caller's: [selectedChannelId] in, [onSelect]
/// out. Collapsing an area is per-reader via [onToggleAreaCollapsed]; non-managers
/// ([canManageAreas] false) never see an empty area header, while managers see
/// empty areas and an unobtrusive "Manage areas" action ([onManageAreas]).
/// Loading, the error and the empty list are the caller's to decide too, and
/// each renders on its own under the server name. The list fills its parent
/// and scrolls on its own, so it sits in a pane or a drawer.
///
/// Key prefixes: `channel_list_header` on the server name, `chat_manage_areas`
/// on the area management action, `chat_household_admin` on the household chat
/// admin action, `chat_area_header_<id>` on each area's
/// collapsible header, `chat_area_unread_<id>` and `chat_area_mention_<id>` on
/// a collapsed area's badges, `channel_list_dm_header` on the direct messages'
/// heading, `channel_list_other_header` on the other channels' heading,
/// `channel_tile_<id>` on each channel, `channel_unread_<id>` on a channel's
/// unread count, `channel_mention_<id>` on its unread mentions,
/// `channel_online_<id>` on a direct message's online badge, and
/// `channel_room_<id>` on who is in a channel's voice room
/// ([ChatChannelItem.roomPeople], #5939).
///
/// ```dart
/// QuarkChannelList(
///   serverName: controller.serverName,
///   channels: controller.channels,
///   areas: controller.areas,
///   canManageAreas: controller.canManageAreas,
///   onToggleAreaCollapsed: controller.toggleAreaCollapsed,
///   onManageAreas: openManageAreas,
///   directMessages: controller.directMessages,
///   selectedChannelId: controller.channelId,
///   isLoading: controller.isLoadingChannels,
///   error: channelsError,
///   onSelect: openChannel,
/// );
/// ```
class QuarkChannelList extends StatelessWidget {
  /// Creates the list of [channels] on [serverName].
  const QuarkChannelList({
    required this.serverName,
    required this.channels,
    this.areas = const [],
    this.canManageAreas = false,
    this.onToggleAreaCollapsed,
    this.onManageAreas,
    this.onManageHouseholdChat,
    this.directMessages = const [],
    this.otherChannels = const [],
    this.selectedChannelId,
    this.isLoading = false,
    this.error,
    this.onSelect,
    this.householdEmoji = const {},
    this.avatarBuilder,
    super.key,
  });

  /// The server the channels belong to, shown as the list's heading.
  final String serverName;

  /// The channels, in the order they are shown.
  final List<ChatChannelItem> channels;

  /// Named household areas in display order (#3560). Ungrouped channels render
  /// above every area.
  final List<ChatChannelAreaItem> areas;

  /// Whether the signed-in account can create, rename, reorder and delete
  /// household areas (#3560). When false, areas with zero channels in
  /// [channels] are hidden.
  final bool canManageAreas;

  /// Called with an area's id when its collapsible header is tapped.
  final ValueChanged<String>? onToggleAreaCollapsed;

  /// Opens area management when [canManageAreas] is true.
  final VoidCallback? onManageAreas;

  /// Opens household chat admin controls when provided (#3555, #5553).
  final VoidCallback? onManageHouseholdChat;

  /// Direct messages, listed apart under "Direct messages", each drawn with a
  /// person and named for the people in it. Empty shows no heading.
  final List<ChatChannelItem> directMessages;

  /// Channels listed apart, under "Other channels": for an admin, the ones
  /// they can manage but are not in. Empty shows no heading.
  final List<ChatChannelItem> otherChannels;

  /// The id of the open channel, highlighted. Null highlights nothing.
  final String? selectedChannelId;

  /// Whether the channels are still loading. Shows a spinner in place of
  /// them.
  final bool isLoading;

  /// A sentence saying why the channels could not be loaded, composed by the
  /// caller. Shown in place of them.
  final String? error;

  /// Called with the id of the channel that was tapped. Null makes the rows
  /// inert.
  final ValueChanged<String>? onSelect;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// each channel's preview.
  final Map<String, ImageProvider> householdEmoji;

  /// Builds the picture of someone in a channel's voice room from their id at
  /// a diameter; null draws their initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onSelect = this.onSelect;
    final onManageAreas = this.onManageAreas;
    final onManageHouseholdChat = this.onManageHouseholdChat;
    final knownAreaIds = {for (final a in areas) a.id};
    final ungrouped = [
      for (final c in channels)
        if (c.areaId == null || !knownAreaIds.contains(c.areaId)) c,
    ];
    final trailingSections = [
      ('channel_list_dm_header', 'Direct messages', directMessages),
      ('channel_list_other_header', 'Other channels', otherChannels),
    ];
    final hasVisibleManagedAreas = canManageAreas && areas.isNotEmpty;

    return ListView(
      padding: EdgeInsets.all(tokens.spacingSm),
      children: [
        Padding(
          key: const ValueKey('channel_list_header'),
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm,
            vertical: tokens.spacingXs,
          ),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
                  child: Text(
                    serverName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.foreground,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (canManageAreas && onManageAreas != null)
                IconButton(
                  key: const ValueKey('chat_manage_areas'),
                  tooltip: 'Manage areas',
                  icon: Icon(
                    QuarkIcons.arrange,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                  onPressed: onManageAreas,
                ),
              if (onManageHouseholdChat != null)
                IconButton(
                  key: const ValueKey('chat_household_admin'),
                  tooltip: 'Household chat',
                  icon: Icon(
                    QuarkIcons.shield_outlined,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                  onPressed: onManageHouseholdChat,
                ),
            ],
          ),
        ),
        if (isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else if (error != null)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(error, style: TextStyle(color: tokens.error)),
          )
        else if (channels.isEmpty &&
            directMessages.isEmpty &&
            !hasVisibleManagedAreas)
          const EmptyStateWidget(
            icon: QuarkIcons.forum_outlined,
            headline: 'No channels yet',
          )
        else ...[
          for (final channel in ungrouped)
            ChatChannelTile(
              channel: channel,
              isSelected: channel.id == selectedChannelId,
              onSelect: onSelect,
              householdEmoji: householdEmoji,
              avatarBuilder: avatarBuilder,
            ),
          for (final area in areas) ..._buildAreaSection(area),
          for (final (headingKey, heading, items) in trailingSections)
            if (items.isNotEmpty) ...[
              ChatChannelListHeading(key: ValueKey(headingKey), label: heading),
              for (final channel in items)
                ChatChannelTile(
                  channel: channel,
                  isSelected: channel.id == selectedChannelId,
                  onSelect: onSelect,
                  householdEmoji: householdEmoji,
                  avatarBuilder: avatarBuilder,
                ),
            ],
        ],
      ],
    );
  }

  List<Widget> _buildAreaSection(ChatChannelAreaItem area) {
    final areaChannels = [
      for (final c in channels)
        if (c.areaId == area.id) c,
    ];
    if (!canManageAreas && areaChannels.isEmpty) {
      return const [];
    }
    final unread =
        area.unreadCount ??
        areaChannels.fold<int>(0, (sum, c) => sum + c.unreadCount);
    final mentions =
        area.mentionCount ??
        areaChannels.fold<int>(0, (sum, c) => sum + c.mentionCount);
    return [
      ChatChannelAreaHeader(
        area: area,
        unreadCount: unread,
        mentionCount: mentions,
        onToggle: onToggleAreaCollapsed,
      ),
      if (!area.isCollapsed)
        for (final channel in areaChannels)
          ChatChannelTile(
            channel: channel,
            isSelected: channel.id == selectedChannelId,
            onSelect: onSelect,
            householdEmoji: householdEmoji,
            avatarBuilder: avatarBuilder,
          ),
    ];
  }
}
