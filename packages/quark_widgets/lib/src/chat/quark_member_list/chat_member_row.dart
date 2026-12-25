import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_avatar.dart';
import '../../core/quark_menu_button.dart';
import '../../models/chat_member_item.dart';
import '../../models/chat_permission_preset.dart';
import '../../models/quark_menu_entry.dart';
import '../../theme/quark_tokens.dart';
import '../quark_message_list/chat_message_row/chat_name_label.dart';
import '../quark_presence_badge.dart';

/// One row of a `QuarkMemberList`: an account with its avatar, or a group
/// with a chevron that shows whether its accounts are listed under it, and
/// under the name, the account behind a nickname, or behind an alias when the
/// viewer may see it,
/// and the row's permission preset or Custom. Above those is the label the
/// account chose for this chat (#5386), if any. An account that
/// [ChatMemberItem.isOnline] gets a [QuarkPresenceBadge] on its avatar.
///
/// A part of `QuarkMemberList`, tested through it.
///
/// Key prefixes: `member_online_<id>` on an online account's badge,
/// `member_verify_<id>` on the identity verification button,
/// `member_remove_<id>` on the remove button,
/// `member_message_<id>` on the Message button, `member_alias_<id>` on
/// the alias button, and `member_more_<id>` on the menu, whose rows are
/// `member_edit_nickname_<id>`, `member_edit_label_<id>`,
/// `member_clear_nickname_<id>`,
/// `member_clear_label_<id>` and `member_remove_<id>`.
class ChatMemberRow extends StatelessWidget {
  /// Creates the row for [member].
  const ChatMemberRow({
    required this.member,
    this.avatarBuilder,
    this.avatarSize = QuarkAvatar.defaultSize,
    this.isExpanded = false,
    this.indent = 0,
    this.onTap,
    this.onRemove,
    this.onMessage,
    this.onEditAlias,
    this.onEditNickname,
    this.onEditLabel,
    this.onClearNickname,
    this.onClearLabel,
    this.onVerify,
    super.key,
  });

  /// The member this row shows.
  final ChatMemberItem member;

  /// Builds an account's avatar from its id. Null draws a [QuarkAvatar]
  /// with its initials. Groups draw a group glyph instead.
  final Widget Function(BuildContext context, String userId)? avatarBuilder;

  /// The diameter of the avatar.
  final double avatarSize;

  /// Whether a group's accounts are listed under it. Ignored for an account.
  final bool isExpanded;

  /// The extra leading padding, for an account listed under its group.
  final double indent;

  /// Called when the row is tapped. Null makes it inert.
  final VoidCallback? onTap;

  /// Removes the member from the channel. Null leaves the button out.
  final VoidCallback? onRemove;

  /// Messages the account. Null leaves the button out.
  final VoidCallback? onMessage;

  /// Asks to rename the account's alias in an anonymous channel. Null
  /// leaves the button out.
  final VoidCallback? onEditAlias;

  /// Asks for the account's own nickname (#5422), as [onEditLabel] describes.
  final VoidCallback? onEditNickname;

  /// Asks for the account's own label for this chat (#5386). It, the nickname
  /// and clearing either are in a menu, which [onRemove] then moves into, so the
  /// name keeps its room. Null leaves the row out of the menu; with all four
  /// null there is no menu.
  final VoidCallback? onEditLabel;

  /// Clears the account's nickname, as [onEditLabel] describes.
  final VoidCallback? onClearNickname;

  /// Clears the account's label, as [onEditLabel] describes.
  final VoidCallback? onClearLabel;

  /// Opens identity key verification for this account (#2748). Null leaves
  /// the button out.
  final VoidCallback? onVerify;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final permissions = member.permissions;
    final avatarBuilder = this.avatarBuilder;
    final onRemove = this.onRemove;
    final onMessage = this.onMessage;
    final onEditAlias = this.onEditAlias;
    final label = member.label;
    final menu = [
      if (onEditNickname != null)
        QuarkMenuEntry(
          key: ValueKey('member_edit_nickname_${member.id}'),
          label: member.accountName == null
              ? 'Choose a nickname'
              : 'Change your nickname',
          icon: QuarkIcons.person_outline,
          onSelected: onEditNickname,
        ),
      if (onEditLabel != null)
        QuarkMenuEntry(
          key: ValueKey('member_edit_label_${member.id}'),
          label: label == null ? 'Add a label' : 'Change your label',
          icon: QuarkIcons.edit_outlined,
          onSelected: onEditLabel,
        ),
      if (onClearNickname != null)
        QuarkMenuEntry(
          key: ValueKey('member_clear_nickname_${member.id}'),
          label: 'Clear nickname',
          icon: QuarkIcons.edit_outlined,
          onSelected: onClearNickname,
        ),
      if (onClearLabel != null)
        QuarkMenuEntry(
          key: ValueKey('member_clear_label_${member.id}'),
          label: 'Clear label',
          icon: QuarkIcons.edit_outlined,
          onSelected: onClearLabel,
        ),
    ];
    final onVerify = this.onVerify;
    final (
      verifyIcon,
      verifyColor,
      verifyTooltip,
    ) = switch (member.trustStatus) {
      ChatMemberTrustStatus.verified => (
        QuarkIcons.verified_outlined,
        tokens.success,
        'Identity key verified',
      ),
      ChatMemberTrustStatus.changed => (
        QuarkIcons.warning_amber,
        tokens.warning,
        'Identity key changed — review',
      ),
      ChatMemberTrustStatus.unverified || null => (
        QuarkIcons.shield_outlined,
        tokens.mutedForeground,
        'Verify identity key',
      ),
    };
    final details = [
      ?member.accountName,
      if (permissions != null) ChatPermissionPreset.labelOf(permissions),
    ];
    final avatar = member.isGroup
        ? Icon(QuarkIcons.group_outlined, color: tokens.secondaryForeground)
        : avatarBuilder != null
        ? avatarBuilder(context, member.id)
        : QuarkAvatar(id: member.id, name: member.name, size: avatarSize);
    final chevron = member.isGroup
        ? Icon(
            isExpanded ? QuarkIcons.expand_less : QuarkIcons.expand_more,
            color: tokens.secondaryForeground,
          )
        : null;

    return ListTile(
      dense: true,
      contentPadding: EdgeInsetsDirectional.only(
        start: tokens.spacingSm + indent,
        end: tokens.spacingSm,
      ),
      minLeadingWidth: 0,
      leading: SizedBox.square(
        dimension: avatarSize,
        child: member.isOnline && !member.isGroup
            ? QuarkPresenceBadge(
                key: ValueKey('member_online_${member.id}'),
                child: avatar,
              )
            : avatar,
      ),
      title: Text(
        member.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: tokens.foreground),
      ),
      subtitle: label == null && details.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (label != null) ChatNameLabel(label),
                if (details.isNotEmpty)
                  Text(
                    details.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: tokens.mutedForeground),
                  ),
              ],
            ),
      trailing:
          onRemove == null &&
              onMessage == null &&
              onEditAlias == null &&
              menu.isEmpty &&
              onVerify == null
          ? chevron
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onVerify != null)
                  IconButton(
                    key: ValueKey('member_verify_${member.id}'),
                    tooltip: verifyTooltip,
                    icon: Icon(verifyIcon, size: 18, color: verifyColor),
                    onPressed: onVerify,
                  ),
                if (onEditAlias != null)
                  IconButton(
                    key: ValueKey('member_alias_${member.id}'),
                    tooltip: 'Change alias of ${member.name}',
                    icon: Icon(
                      QuarkIcons.edit_outlined,
                      size: 18,
                      color: tokens.mutedForeground,
                    ),
                    onPressed: onEditAlias,
                  ),
                if (onMessage != null)
                  IconButton(
                    key: ValueKey('member_message_${member.id}'),
                    tooltip: 'Message ${member.name}',
                    icon: Icon(
                      QuarkIcons.forum_outlined,
                      size: 18,
                      color: tokens.mutedForeground,
                    ),
                    onPressed: onMessage,
                  ),
                if (menu.isNotEmpty)
                  QuarkMenuButton(
                    key: ValueKey('member_more_${member.id}'),
                    tooltip: 'More for ${member.name}',
                    iconSize: 18,
                    entries: [
                      ...menu,
                      if (onRemove != null)
                        QuarkMenuEntry(
                          key: ValueKey('member_remove_${member.id}'),
                          label: 'Remove',
                          icon: QuarkIcons.close,
                          destructive: true,
                          onSelected: onRemove,
                        ),
                    ],
                  )
                else if (onRemove != null)
                  IconButton(
                    key: ValueKey('member_remove_${member.id}'),
                    tooltip: 'Remove ${member.name}',
                    icon: Icon(
                      QuarkIcons.close,
                      size: 18,
                      color: tokens.mutedForeground,
                    ),
                    onPressed: onRemove,
                  ),
                ?chevron,
              ],
            ),
      onTap: onTap,
    );
  }
}
