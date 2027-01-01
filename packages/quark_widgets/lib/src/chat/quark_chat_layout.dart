import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../layout/quark_display_features.dart';
import '../layout/quark_resizable_pane.dart';
import '../layout/quark_sheet.dart';
import '../layout/quark_split_view.dart';
import '../theme/quark_tokens.dart';

/// The chat page's frame: channels, then messages, then members, side by side
/// on a wide window. On a narrow one it is the channel list full screen, or
/// one channel full screen with the members in a sheet (#4232).
///
/// It collapses at [collapseBreakpoint], the same window width as
/// [QuarkSplitView], so chat changes layout where every other sidebar page
/// does. The split view itself is not reused because it stacks its sidebar
/// into one shared scroll view, and a chat pane is three scroll views of its
/// own.
///
/// The panes are the caller's widgets: usually a `QuarkChannelList`, a
/// `Column` of a `QuarkMessageList` over a `QuarkMessageComposer`, and a
/// `QuarkMemberList`. In the collapsed layout, which screen shows is the
/// caller's: [isChannelOpen] false shows [channelList] alone, and true shows
/// [messages] under [header], with a back button before it that fires
/// [onCloseChannel]. Whether the member sheet is showing is the caller's
/// too: [isMemberListOpen] in, [onToggleMemberList] out, fired by the button
/// after [header], by a tap on the scrim and by the [QuarkSheet]'s close
/// button. System back closes an open sheet (#2585), then the channel,
/// through the same callbacks, and leaves the page only from the list.
/// Nothing slides: the screens and the sheet appear in place, so there is no
/// motion to reduce.
///
/// In the wide layout each side pane is a [QuarkResizablePane]: drag its
/// inner edge to resize it, or below its min width to collapse it (#4294).
/// Their widths and collapsed flags are the caller's as well:
/// [channelPaneWidth] and [isChannelPaneCollapsed] in,
/// [onChannelPaneWidthChanged] and [onChannelPaneCollapsedChanged] out, and
/// the same four for the member pane. A collapsed pane disappears entirely,
/// with no rail; the buttons beside [header], which the wide layout shows
/// once a collapse callback is supplied, hide and reopen it. Each pane may
/// take a quarter of the window, so the messages always keep half.
///
/// A side conversation (#3561), [branch], usually a `QuarkBranchPanel`,
/// opens beside the messages. On a wide window it takes the member pane's
/// place as a [QuarkResizablePane] of its own width, [branchPaneWidth] in
/// and [onBranchPaneWidthChanged] out, and the members button stands aside
/// until it closes. On a narrow one it opens as a [QuarkSheet] titled
/// [branchTitle] over the messages, ahead of the member sheet, and its
/// close button, the scrim and system back fire [onCloseBranch]. Null
/// [branch] is no side conversation open.
///
/// Key prefixes: `chat_layout_channels`, `chat_layout_messages` and
/// `chat_layout_members` on the three panes, `chat_layout_branch` on the
/// side conversation's pane or sheet, `chat_layout_channels_toggle`,
/// `chat_layout_back` and `chat_layout_members_toggle` on the buttons beside
/// [header],
/// [QuarkResizablePane]'s keys with the ids `chat_channels`,
/// `chat_members` and `chat_branch` on the wide layout's panes and handles,
/// `chat_layout_scrim` behind an open sheet, and [QuarkSheet]'s
/// `quark_sheet_close` on the member and side conversation sheets' close
/// buttons.
///
/// ```dart
/// QuarkChatLayout(
///   header: Text('# ${controller.channelName}'),
///   channelList: QuarkChannelList(...),
///   messages: Column(
///     children: [
///       Expanded(child: QuarkMessageList(...)),
///       QuarkMessageComposer(onSend: controller.send),
///     ],
///   ),
///   memberList: QuarkMemberList(...),
///   isChannelOpen: channelId != null,
///   onCloseChannel: () => context.go('/chat'),
///   isMemberListOpen: controller.isMemberSheetOpen,
///   onToggleMemberList: controller.toggleMemberSheet,
/// );
/// ```
class QuarkChatLayout extends StatelessWidget {
  /// Creates the frame around [channelList], [messages] and [memberList].
  const QuarkChatLayout({
    required this.channelList,
    required this.messages,
    this.memberList,
    this.header,
    this.isChannelOpen = true,
    this.onCloseChannel,
    this.isMemberListOpen = false,
    this.showsMemberButton = true,
    this.onToggleMemberList,
    this.channelPaneWidth = channelListWidth,
    this.isChannelPaneCollapsed = false,
    this.onChannelPaneWidthChanged,
    this.onChannelPaneCollapsedChanged,
    this.memberPaneWidth = memberListWidth,
    this.isMemberPaneCollapsed = false,
    this.onMemberPaneWidthChanged,
    this.onMemberPaneCollapsedChanged,
    this.branch,
    this.branchTitle = 'Side conversation',
    this.onCloseBranch,
    this.branchPaneWidth = branchWidth,
    this.onBranchPaneWidthChanged,
    super.key,
  });

  /// The window width below which the layout collapses to one screen at a
  /// time, [QuarkSplitView]'s.
  static const double collapseBreakpoint = QuarkSplitView.collapseBreakpoint;

  /// The default width of the channel pane in the wide layout.
  static const double channelListWidth = QuarkSplitView.defaultSidebarWidth;

  /// The default width of the member pane in the wide layout.
  static const double memberListWidth = 240;

  /// The default width of a side conversation's pane in the wide layout.
  static const double branchWidth = 360;

  /// The share of the window each side pane may take, so the two together
  /// leave the messages at least half.
  static const double paneMaxFraction = 0.25;

  /// The channel list: a pane when wide, the whole screen when collapsed and
  /// no channel [isChannelOpen].
  final Widget channelList;

  /// The open channel's messages and composer, given the remaining height
  /// and width. Always showing when wide, and when collapsed while
  /// [isChannelOpen].
  final Widget messages;

  /// The member list: a pane when wide, a sheet when collapsed. Null leaves
  /// it and its button out.
  final Widget? memberList;

  /// A title above [messages], such as the channel's name. In the collapsed
  /// layout it sits between the back and members buttons.
  final Widget? header;

  /// Whether the collapsed layout shows the open channel rather than the
  /// channel list. Ignored when wide.
  final bool isChannelOpen;

  /// Fires when the collapsed layout's back button is tapped, or system back
  /// pressed, while [isChannelOpen], with the caller expected to show the
  /// channel list. Null leaves the button out.
  final VoidCallback? onCloseChannel;

  /// Whether the member sheet is showing in the collapsed layout. Ignored
  /// when wide.
  final bool isMemberListOpen;

  /// Whether the narrow layout has a button for the member sheet after
  /// [header]. False when [header] offers the sheet itself, as from a menu.
  /// Ignored when wide.
  final bool showsMemberButton;

  /// Fires when the member button or the scrim behind the sheet is tapped,
  /// with the caller expected to flip [isMemberListOpen]. Null disables the
  /// button.
  final VoidCallback? onToggleMemberList;

  /// The channel pane's width in the wide layout. Ignored when collapsed.
  final double channelPaneWidth;

  /// Whether the channel pane is hidden in the wide layout. Ignored when
  /// narrow.
  final bool isChannelPaneCollapsed;

  /// Fires with the channel pane's new width as its handle is dragged. Null
  /// keeps the pane at [channelPaneWidth].
  final ValueChanged<double>? onChannelPaneWidthChanged;

  /// Fires when the channel pane is collapsed or reopened in the wide
  /// layout, by its handle or the button beside [header]. Null leaves the
  /// button out and keeps the pane open.
  final ValueChanged<bool>? onChannelPaneCollapsedChanged;

  /// The member pane's width in the wide layout.
  final double memberPaneWidth;

  /// Whether the member pane is hidden in the wide layout. Ignored when
  /// narrow.
  final bool isMemberPaneCollapsed;

  /// Fires with the member pane's new width as its handle is dragged. Null
  /// keeps the pane at [memberPaneWidth].
  final ValueChanged<double>? onMemberPaneWidthChanged;

  /// Fires when the member pane is collapsed or reopened in the wide layout,
  /// by its handle or the button beside [header]. Null leaves the button out
  /// and keeps the pane open.
  final ValueChanged<bool>? onMemberPaneCollapsedChanged;

  /// The open side conversation: a pane in the member pane's place when
  /// wide, a sheet when narrow. Null when none is open.
  final Widget? branch;

  /// The narrow layout's sheet title for [branch], usually
  /// `QuarkBranchPanel.titleFor` its parent.
  final String branchTitle;

  /// Fires when the narrow layout's sheet is closed by its button, the
  /// scrim or system back, with the caller expected to clear [branch].
  final VoidCallback? onCloseBranch;

  /// The side conversation pane's width in the wide layout.
  final double branchPaneWidth;

  /// Fires with the side conversation pane's new width as its handle is
  /// dragged. Null keeps the pane at [branchPaneWidth].
  final ValueChanged<double>? onBranchPaneWidthChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final memberList = this.memberList;
    final branch = this.branch;
    final header = this.header;
    final wide = !QuarkSplitView.isCollapsed(context);
    final onChannelPaneCollapsedChanged = this.onChannelPaneCollapsedChanged;
    final onMemberPaneCollapsedChanged = this.onMemberPaneCollapsedChanged;
    final onCloseChannel = this.onCloseChannel;
    // The narrow layout goes back to the channel list; the wide one hides
    // and shows the channel pane once the caller lets it collapse.
    final channelButton = !wide
        ? onCloseChannel == null
              ? null
              : (
                  key: 'chat_layout_back',
                  icon: QuarkIcons.arrow_back,
                  tooltip: 'Channels',
                  onPressed: onCloseChannel,
                )
        : onChannelPaneCollapsedChanged == null
        ? null
        : (
            key: 'chat_layout_channels_toggle',
            icon: QuarkIcons.menu,
            tooltip: isChannelPaneCollapsed ? 'Show channels' : 'Hide channels',
            onPressed: () =>
                onChannelPaneCollapsedChanged(!isChannelPaneCollapsed),
          );
    final memberButton =
        memberList == null || (wide ? branch != null : !showsMemberButton)
        ? null
        : !wide
        ? (tooltip: 'Members', onPressed: onToggleMemberList)
        : onMemberPaneCollapsedChanged == null
        ? null
        : (
            tooltip: isMemberPaneCollapsed ? 'Show members' : 'Hide members',
            onPressed: () =>
                onMemberPaneCollapsedChanged(!isMemberPaneCollapsed),
          );
    final headerBar = channelButton == null && memberButton == null
        ? (header == null
              ? null
              : Padding(
                  padding: EdgeInsets.all(tokens.spacingMd),
                  child: header,
                ))
        : Padding(
            // Less the margin around each button's 48dp touch target
            // (#2605), so the header stands as tall as it did and the
            // buttons' visible edges sit where they did.
            padding: EdgeInsets.all(
              tokens.spacingSm - QuarkBarIconButton.tapTargetMargin,
            ),
            child: Row(
              children: [
                if (channelButton != null) ...[
                  QuarkBarIconButton(
                    key: ValueKey(channelButton.key),
                    tooltip: channelButton.tooltip,
                    icon: channelButton.icon,
                    onPressed: channelButton.onPressed,
                  ),
                  SizedBox(width: tokens.spacingSm),
                ],
                Expanded(child: header ?? const SizedBox.shrink()),
                if (memberButton != null) ...[
                  SizedBox(width: tokens.spacingSm),
                  QuarkBarIconButton(
                    key: const ValueKey('chat_layout_members_toggle'),
                    tooltip: memberButton.tooltip,
                    icon: QuarkIcons.group_outlined,
                    onPressed: memberButton.onPressed,
                  ),
                ],
              ],
            ),
          );
    final messagePane = Column(
      key: const ValueKey('chat_layout_messages'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (headerBar != null) ...[
          headerBar,
          Divider(height: 1, color: tokens.border),
        ],
        Expanded(child: messages),
      ],
    );

    if (wide) {
      final split = isChannelPaneCollapsed
          ? null
          : QuarkDisplayFeatures.of(
              context,
            ).splitFor(direction: Directionality.of(context));
      final channelSurface = Material(
        key: const ValueKey('chat_layout_channels'),
        color: tokens.sidebar,
        child: channelList,
      );
      final trailingPanes = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: messagePane),
          if (branch != null)
            QuarkResizablePane(
              id: 'chat_branch',
              semanticLabel: 'Resize side conversation',
              edge: QuarkPaneEdge.end,
              width: branchPaneWidth,
              defaultWidth: branchWidth,
              maxFraction: split == null ? paneMaxFraction : 0.45,
              onWidthChanged: onBranchPaneWidthChanged,
              child: Material(
                key: const ValueKey('chat_layout_branch'),
                color: tokens.background,
                child: branch,
              ),
            )
          else if (memberList != null)
            QuarkResizablePane(
              id: 'chat_members',
              semanticLabel: 'Resize members',
              edge: QuarkPaneEdge.end,
              width: memberPaneWidth,
              defaultWidth: memberListWidth,
              isCollapsed: isMemberPaneCollapsed,
              maxFraction: split == null ? paneMaxFraction : 0.45,
              onWidthChanged: onMemberPaneWidthChanged,
              onCollapsedChanged: onMemberPaneCollapsedChanged,
              child: Material(
                key: const ValueKey('chat_layout_members'),
                color: tokens.sidebar,
                child: memberList,
              ),
            ),
        ],
      );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QuarkResizablePane(
            id: 'chat_channels',
            semanticLabel: 'Resize channels',
            width: split?.paneWidth ?? channelPaneWidth,
            defaultWidth: channelListWidth,
            minWidth: split == null ? QuarkResizablePane.defaultMinWidth : 0,
            maxWidth: split == null
                ? QuarkResizablePane.defaultMaxWidth
                : double.infinity,
            isCollapsed: isChannelPaneCollapsed,
            maxFraction: split == null ? paneMaxFraction : 1,
            seamWidth: split?.seamWidth ?? QuarkResizablePane.handleWidth,
            onWidthChanged: onChannelPaneWidthChanged,
            onCollapsedChanged: onChannelPaneCollapsedChanged,
            // A Material, not a ColoredBox: the lists' ListTiles paint their
            // ink on the nearest Material, which a ColoredBox would cover.
            child: split == null
                ? channelSurface
                : QuarkDisplayFeatures.scopeToSubScreen(
                    context,
                    split.paneSubScreen,
                    child: channelSurface,
                  ),
          ),
          Expanded(
            child: split == null
                ? trailingPanes
                : QuarkDisplayFeatures.scopeToSubScreen(
                    context,
                    split.contentSubScreen,
                    child: trailingPanes,
                  ),
          ),
        ],
      );
    }

    // A Material, not a ColoredBox: the lists' ListTiles paint their ink on
    // the nearest Material, which a ColoredBox would cover.
    if (!isChannelOpen) {
      return Material(
        key: const ValueKey('chat_layout_channels'),
        color: tokens.sidebar,
        child: channelList,
      );
    }

    final scrimColor = tokens.background.withValues(alpha: 0.7);
    // One sheet at a time: a side conversation ahead of the members.
    final sheet = branch != null
        ? (
            key: 'chat_layout_branch',
            title: branchTitle,
            onClose: onCloseBranch,
            child: branch,
          )
        : isMemberListOpen && memberList != null
        ? (
            key: 'chat_layout_members',
            title: 'Members',
            onClose: onToggleMemberList,
            child: memberList,
          )
        : null;

    // Back closes the sheet, then the channel, before it leaves the page.
    final goBack = sheet != null ? sheet.onClose : onCloseChannel;
    return PopScope(
      canPop: goBack == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) goBack?.call();
      },
      child: Stack(
        children: [
          messagePane,
          if (sheet != null) ...[
            ModalBarrier(
              key: const ValueKey('chat_layout_scrim'),
              color: scrimColor,
              onDismiss: sheet.onClose,
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Material(
                key: ValueKey(sheet.key),
                color: tokens.sidebar,
                elevation: 8,
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(tokens.radiusLg),
                ),
                clipBehavior: Clip.antiAlias,
                child: QuarkSheet(
                  title: sheet.title,
                  onClose: sheet.onClose ?? () {},
                  scrollable: false,
                  child: sheet.child,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
