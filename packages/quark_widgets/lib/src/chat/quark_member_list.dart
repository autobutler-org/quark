import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/chat_member_item.dart';
import '../models/chat_permission.dart';
import '../theme/quark_tokens.dart';
import 'quark_member_list/chat_member_row.dart';

/// The people in a chat channel: accounts with their avatars, and groups the
/// channel is shared with, each of which expands to list its accounts. Each
/// row names its permission preset, or Custom for a set that matches none.
///
/// Which groups are expanded is the caller's: [expandedIds] in,
/// [onToggleExpanded] out. Loading, the error and the empty list are the
/// caller's to decide too. The list fills its parent and scrolls on its own,
/// so it sits in a pane or a sheet.
///
/// The add and remove buttons are for a caller holding
/// [ChatPermission.manageMembers] in [permissions]: anyone else never sees
/// them, whatever callbacks are passed. The Quark still decides; a remove it
/// refuses comes back through the caller's error.
///
/// [onMessage] puts a Message button on every account but [selfId], in a
/// group or not, whatever the caller may manage (#2423).
///
/// In an anonymous channel (#2949) each account's name is its alias, and a
/// viewer allowed to see the account behind it gets the username beside it
/// as [ChatMemberItem.accountName]. [onEditAlias] puts a button on every
/// account, in a group or not, for a caller holding
/// [ChatPermission.manageMembers], and on [selfId]'s own row for anyone.
///
/// Elsewhere an account with a nickname (#5386) is named by it, with its
/// username as [ChatMemberItem.accountName]. [onEditNickname] offers [selfId]'s
/// own in a menu on its row, [onClearNickname] puts Clear nickname in one on
/// the other rows that have one, and Remove joins it there. An account's
/// label for this chat is under its name: [onEditLabel] offers it on [selfId]'s
/// row, and [onClearLabel] puts Clear label on everyone else's that has one.
///
/// An account whose [ChatMemberItem.isOnline] is set has a dot on its
/// avatar, with the tooltip and label "Online" (#4636). The caller leaves it
/// unset for every account in an anonymous channel.
///
/// [onVerifyMember] puts an identity verification button on every account but
/// [selfId], in a group or not, reflecting [ChatMemberItem.trustStatus]
/// (#2748).
///
/// Key prefixes: `member_row_<id>` on each top-level row, where tapping a
/// group's row expands or collapses it, `member_row_<groupId>_<id>` on an
/// account listed under an expanded group, `member_list_add` on the add
/// button, `member_verify_<id>` on an account's identity verification button,
/// `member_remove_<id>` on each row's remove button,
/// `member_message_<id>` on an account's Message button,
/// `member_more_<id>` on a row's menu, with `member_edit_nickname_<id>`,
/// `member_edit_label_<id>`,
/// `member_clear_nickname_<id>` and `member_clear_label_<id>` in it,
/// `member_alias_<id>` on an account's alias button, and
/// `member_online_<id>` on an online account's presence badge.
///
/// ```dart
/// QuarkMemberList(
///   members: controller.members,
///   permissions: controller.selectedPermissions,
///   expandedIds: controller.expandedGroupIds,
///   onToggleExpanded: controller.toggleGroup,
///   onAddMembers: openShareSheet,
///   onRemove: controller.removeMember,
///   selfId: '${controller.userId}',
///   onMessage: controller.messageUser,
///   avatarBuilder: (context, userId) => AppAvatar(userId: userId),
/// );
/// ```
class QuarkMemberList extends StatelessWidget {
  /// Creates the list of [members].
  const QuarkMemberList({
    required this.members,
    this.permissions = const {},
    this.expandedIds = const {},
    this.onToggleExpanded,
    this.onAddMembers,
    this.onRemove,
    this.onMessage,
    this.onEditAlias,
    this.onEditNickname,
    this.onEditLabel,
    this.onClearNickname,
    this.onClearLabel,
    this.onVerifyMember,
    this.selfId,
    this.avatarBuilder,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The diameter of each avatar.
  static const double avatarSize = 28;

  /// The members, in the order they are shown.
  final List<ChatMemberItem> members;

  /// What the signed-in account may do in the channel. The add and remove
  /// buttons need [ChatPermission.manageMembers].
  final Set<ChatPermission> permissions;

  /// The ids of the groups whose accounts are listed under them.
  final Set<String> expandedIds;

  /// Called with a group's id when its row is tapped, with the caller
  /// expected to add it to or remove it from [expandedIds]. Null makes group
  /// rows inert.
  final ValueChanged<String>? onToggleExpanded;

  /// Opens whatever adds members, such as a share sheet. Null, or a caller
  /// without [ChatPermission.manageMembers], leaves the button out.
  final VoidCallback? onAddMembers;

  /// Called with a top-level row's id to remove it from the channel. Null,
  /// or a caller without [ChatPermission.manageMembers], leaves the buttons
  /// out.
  final ValueChanged<String>? onRemove;

  /// Called with an account's id to message them. Null leaves the buttons
  /// out.
  final ValueChanged<String>? onMessage;

  /// Called with an account's id to rename its alias in an anonymous
  /// channel. Null leaves the buttons out; a caller without
  /// [ChatPermission.manageMembers] gets one only on [selfId]'s row.
  final ValueChanged<String>? onEditAlias;

  /// Called to change [selfId]'s own nickname, the one in every chat (#5422).
  /// Null leaves it out, as in an anonymous channel, which shows none.
  final VoidCallback? onEditNickname;

  /// Called to change [selfId]'s own label for this chat. Null leaves it out,
  /// as in an anonymous channel, which has none.
  final VoidCallback? onEditLabel;

  /// Called with an account's id to clear its label. Null leaves it out; the
  /// caller passes it only to an admin.
  final ValueChanged<String>? onClearLabel;

  /// Called with an account's id to clear its nickname. Null leaves it out, and
  /// [selfId]'s row has [onEditNickname] in its place.
  /// The caller passes it only to an admin, and never in an anonymous
  /// channel, whose [ChatMemberItem.accountName] is no nickname's.
  final ValueChanged<String>? onClearNickname;

  /// Called with an account's id to review or verify its chat identity key
  /// (#2748). Shown on every account row except [selfId]; null leaves the
  /// buttons out.
  final ValueChanged<String>? onVerifyMember;

  /// The signed-in account's id, whose row gets no Message button and
  /// always an alias button. Null when unknown.
  final String? selfId;

  /// Builds the avatar for an account's id, [avatarSize] across. Null draws
  /// a `QuarkAvatar` with the account's initials.
  final Widget Function(BuildContext context, String userId)? avatarBuilder;

  /// Whether the members are still loading. Shows a spinner in place of
  /// them.
  final bool isLoading;

  /// A sentence saying why the members could not be loaded, composed by the
  /// caller. Shown in place of them.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onToggleExpanded = this.onToggleExpanded;
    final avatarBuilder = this.avatarBuilder;
    final manages = permissions.contains(ChatPermission.manageMembers);
    final onAddMembers = manages ? this.onAddMembers : null;
    final onRemove = manages ? this.onRemove : null;
    final onMessage = this.onMessage;
    final onEditAlias = this.onEditAlias;
    final onClearNickname = this.onClearNickname;
    final onVerifyMember = this.onVerifyMember;
    final onClearLabel = this.onClearLabel;
    bool isSelf(ChatMemberItem member) =>
        !member.isGroup && member.id == selfId;
    VoidCallback? nicknaming(ChatMemberItem member) =>
        isSelf(member) ? onEditNickname : null;
    VoidCallback? labeling(ChatMemberItem member) =>
        isSelf(member) ? onEditLabel : null;
    VoidCallback? clearingLabel(ChatMemberItem member) =>
        onClearLabel == null || member.label == null || member.id == selfId
        ? null
        : () => onClearLabel(member.id);
    VoidCallback? clearing(ChatMemberItem member) =>
        onClearNickname == null ||
            member.accountName == null ||
            nicknaming(member) != null
        ? null
        : () => onClearNickname(member.id);
    VoidCallback? renaming(ChatMemberItem member) =>
        onEditAlias == null ||
            member.isGroup ||
            !(manages || member.id == selfId)
        ? null
        : () => onEditAlias(member.id);
    VoidCallback? messaging(ChatMemberItem member) =>
        onMessage == null || member.isGroup || member.id == selfId
        ? null
        : () => onMessage(member.id);
    VoidCallback? verifying(ChatMemberItem member) =>
        onVerifyMember == null || member.isGroup || member.id == selfId
        ? null
        : () => onVerifyMember(member.id);

    return ListView(
      padding: EdgeInsets.all(tokens.spacingSm),
      children: [
        Padding(
          padding: EdgeInsets.all(tokens.spacingSm),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Members',
                  style: TextStyle(
                    color: tokens.secondaryForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (onAddMembers != null)
                IconButton(
                  key: const ValueKey('member_list_add'),
                  tooltip: 'Add members',
                  icon: const Icon(QuarkIcons.person_add_outlined, size: 20),
                  onPressed: onAddMembers,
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
            padding: EdgeInsets.all(tokens.spacingSm),
            child: Text(error, style: TextStyle(color: tokens.error)),
          )
        else if (members.isEmpty)
          const EmptyStateWidget(
            icon: QuarkIcons.group_outlined,
            headline: 'No members yet',
          )
        else
          for (final member in members) ...[
            ChatMemberRow(
              key: ValueKey('member_row_${member.id}'),
              member: member,
              avatarBuilder: avatarBuilder,
              avatarSize: avatarSize,
              isExpanded: expandedIds.contains(member.id),
              onTap: member.isGroup && onToggleExpanded != null
                  ? () => onToggleExpanded(member.id)
                  : null,
              onRemove: onRemove == null ? null : () => onRemove(member.id),
              onMessage: messaging(member),
              onEditAlias: renaming(member),
              onEditNickname: nicknaming(member),
              onEditLabel: labeling(member),
              onClearNickname: clearing(member),
              onClearLabel: clearingLabel(member),
              onVerify: verifying(member),
            ),
            if (member.isGroup && expandedIds.contains(member.id))
              for (final inner in member.members)
                ChatMemberRow(
                  key: ValueKey('member_row_${member.id}_${inner.id}'),
                  member: inner,
                  avatarBuilder: avatarBuilder,
                  avatarSize: avatarSize,
                  indent: tokens.spacingLg,
                  onMessage: messaging(inner),
                  onEditAlias: renaming(inner),
                  onEditNickname: nicknaming(inner),
                  onEditLabel: labeling(inner),
                  onClearNickname: clearing(inner),
                  onClearLabel: clearingLabel(inner),
                  onVerify: verifying(inner),
                ),
          ],
      ],
    );
  }
}
