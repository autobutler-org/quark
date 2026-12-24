import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/access_level.dart';
import '../models/chat_permission.dart';
import '../models/grant_item.dart';
import '../models/principal_item.dart';
import '../models/share_link_expiry.dart';
import '../models/share_link_item.dart';
import '../layout/quark_sheet.dart';
import '../theme/quark_tokens.dart';
import 'share_sheet/add_grant_form.dart';
import 'share_sheet/add_permission_grant_form.dart';
import 'share_sheet/grant_row.dart';
import 'share_sheet/permission_grant_row.dart';
import 'share_sheet/publish_section.dart';
import 'share_sheet/send_copy_section.dart';
import 'share_sheet/share_link_section.dart';

/// Who has access to one file or folder, or who is in a chat channel,
/// controls to change it, and a form to share it with another account or
/// group.
///
/// A file or folder shares at a level ([AccessLevel]). A chat channel shares
/// a set of permissions instead (#2415): pass [heldPermissions], what the
/// signed-in account holds, and the sheet reads [GrantItem.permissions], puts
/// a `QuarkChatPermissionPicker` under each row and in the form, and reports
/// through [onAddPermissions] and [onSetPermissions]. The pickers disable
/// what the account doesn't hold, and clearing a row's last box removes it
/// through [onRevoke] rather than saving an empty set.
///
/// Every value is the caller's: [grants] and [principals] in, [onAdd],
/// [onSetLevel] and [onRevoke] out, and the caller replaces [grants] once a
/// change lands. A row with a change in flight, in [busyKeys], shows progress
/// in place of its controls.
///
/// Access set on the item itself is listed first, each row with a level menu
/// and a remove button. Access inherited from a folder the item is in is
/// listed under **Inherited access**, read-only and naming that folder,
/// because it can only be changed there, which a line under the heading
/// says. The same account or group can appear in both lists.
///
/// The sheet explains its own words: the form says what the chosen level
/// allows and what a built-in group covers, and each level menu entry
/// carries the same sentence, [AccessLevel.description].
///
/// Only a caller who manages sharing, [canManage], gets the form and working
/// controls. The owner level, and changing an owner row, also needs
/// [canGrantOwner]. A row whose [PrincipalItem.keySuffix] is in [lockedKeys]
/// stays read-only either way, such as the caller's own ownership.
///
/// With [onSendCopy], the sheet opens with **Outside this Quark**: a button
/// that sends a copy of the item through another app, and a line saying the
/// copy is the recipient's to keep. It shows whether or not the access has
/// loaded, and shows progress while [isSendingCopy]. The callback gets the
/// button's global bounds, where an iPad anchors the system share menu.
///
/// With [onSetPublished] and [onCopySite], a manager's sheet ends with
/// **Website**: a switch that publishes the folder to anyone who can reach the
/// Quark, and the site's address, [siteUrl], while it is on.
///
/// With [onCreateShareLink], [onCopyShareLink], [onExtendShareLink], and
/// [onRevokeShareLink], a manager's sheet also offers **Share link**: an
/// expiry picker (defaulting to 7 days), an optional password field, and the
/// item's existing expiring links ([shareLinks]) with copy, extend, and remove
/// controls (#1338).
///
/// The caller confirms whatever deserves it, such as removing an owner,
/// before acting on a callback. Show it with [showQuarkSheet], which gives
/// it a title, a close button and a height cap, scrolls it, and moves it
/// clear of the keyboard (#2585).
///
/// Key prefixes, where `<kind>_<id>` is [PrincipalItem.keySuffix]:
/// `share_grant_<kind>_<id>` on each row set on the item,
/// `share_level_<kind>_<id>` on its level menu,
/// `share_level_<kind>_<id>_<level>` on the menu entries,
/// `share_revoke_<kind>_<id>` on its remove button,
/// `share_inherited_<kind>_<id>` on each inherited row,
/// `share_inherited_help` on the line under the inherited heading,
/// `share_add_level_<level>` on the form's level choices,
/// `share_add_level_help` on the line explaining the chosen one,
/// `share_add_everyone_help` on the line explaining a picked built-in group,
/// `share_add_submit` on the share button, `share_send_copy` on the Send a
/// copy button, `share_send_copy_help` on the line above it, `share_publish`
/// on the publish switch, `share_site_url` on the site's address, and the
/// principal picker's
/// `principal_search` and
/// `principal_option_<kind>_<id>`. Sharing permission sets, each row's picker
/// keys start `share_perms_<kind>_<id>` and the form's `share_add_perms`.
///
/// ```dart
/// showQuarkSheet<void>(
///   context,
///   title: 'Share Recipes',
///   builder: (context) => ShareSheet(
///     grants: controller.grants,
///     principals: controller.principals,
///     canManage: controller.canManage,
///     canGrantOwner: controller.canGrantOwner,
///     lockedKeys: controller.lockedKeys,
///     busyKeys: controller.busyKeys,
///     error: shareError,
///     onAdd: add,
///     onSetLevel: setLevel,
///     onRevoke: confirmRevoke,
///   ),
/// );
/// ```
class ShareSheet extends StatelessWidget {
  /// Creates the sheet for the item named [itemName].
  const ShareSheet({
    required this.grants,
    required this.principals,
    this.canManage = false,
    this.canGrantOwner = false,
    this.lockedKeys = const {},
    this.busyKeys = const {},
    this.isLoading = false,
    this.error,
    this.onAdd,
    this.onSetLevel,
    this.onRevoke,
    this.heldPermissions,
    this.onAddPermissions,
    this.onSetPermissions,
    this.onSendCopy,
    this.isSendingCopy = false,
    this.siteUrl,
    this.onSetPublished,
    this.isPublishing = false,
    this.onCopySite,
    this.copyUnavailableReason,
    this.shareLinks = const [],
    this.isCreatingShareLink = false,
    this.busyShareLinkIds = const {},
    this.onCreateShareLink,
    this.onExtendShareLink,
    this.onRevokeShareLink,
    this.onCopyShareLink,
    super.key,
  });

  /// Everyone with access, set on the item or inherited, in the order shown
  /// within each list.
  final List<GrantItem> grants;

  /// The accounts and groups the form offers to share with.
  final List<PrincipalItem> principals;

  /// Whether the caller may change who has access. False leaves the form out
  /// and every control disabled.
  final bool canManage;

  /// Whether the caller may give the owner level, or change an owner row.
  final bool canGrantOwner;

  /// Key suffixes of rows set on the item that stay read-only even for a
  /// manager.
  final Set<String> lockedKeys;

  /// Key suffixes of principals with a change in flight.
  final Set<String> busyKeys;

  /// Whether the access is still loading. Shows a spinner in place of the
  /// lists and the form.
  final bool isLoading;

  /// A sentence saying why loading or the last change failed, composed by
  /// the caller. Shown first.
  final String? error;

  /// Called with who to share with and at what level. Null leaves the form
  /// out.
  final void Function(PrincipalItem principal, AccessLevel level)? onAdd;

  /// Called with whose access to change and the new level. Null disables the
  /// level menus.
  final void Function(PrincipalItem principal, AccessLevel level)? onSetLevel;

  /// Called with whose access to remove. Null disables the remove buttons.
  final ValueChanged<PrincipalItem>? onRevoke;

  /// For a chat channel, what the signed-in account holds and so may grant;
  /// every permission for an admin. Non-null shares permission sets instead
  /// of levels.
  final Set<ChatPermission>? heldPermissions;

  /// For a chat channel, called with who to add and their set. Null leaves
  /// the form out.
  final void Function(PrincipalItem principal, Set<ChatPermission> permissions)?
  onAddPermissions;

  /// For a chat channel, called with whose set to replace and the new one.
  /// Null leaves the row pickers out.
  final void Function(PrincipalItem principal, Set<ChatPermission> permissions)?
  onSetPermissions;

  /// Called with the Send a copy button's global bounds when it is tapped.
  /// Null leaves the Outside this Quark section out.
  final ValueChanged<Rect>? onSendCopy;

  /// Whether a copy is on its way, which shows progress on its button.
  final bool isSendingCopy;

  /// The address a published folder is served at. Null when it is not
  /// published.
  final String? siteUrl;

  /// Called with whether to publish the folder as a website. Null leaves the
  /// Website section out, as for a file.
  final ValueChanged<bool>? onSetPublished;

  /// Whether a change to that is in flight, which disables the
  /// switch.
  final bool isPublishing;

  /// Copies [siteUrl]. Null leaves the Website section out.
  final Future<void> Function(String url)? onCopySite;

  /// Why copying is impossible right now, written by the app; null when it
  /// works.
  final String? copyUnavailableReason;

  /// Expiring public share links already created for this item.
  final List<ShareLinkItem> shareLinks;

  /// Whether a new public share link is currently being created.
  final bool isCreatingShareLink;

  /// IDs of share links currently being extended or removed.
  final Set<int> busyShareLinkIds;

  /// Creates an expiring public share link with the chosen expiry and optional
  /// password. Null leaves the Share link section out.
  final Future<void> Function(ShareLinkExpiry expiry, String password)?
  onCreateShareLink;

  /// Extends or changes the expiry of a share link by its id.
  final void Function(int id, ShareLinkExpiry expiry)? onExtendShareLink;

  /// Revokes and removes a share link by its id.
  final ValueChanged<int>? onRevokeShareLink;

  /// Copies a share link's URL. Null leaves the Share link section out.
  final Future<void> Function(String url)? onCopyShareLink;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onAdd = this.onAdd;
    final onSetLevel = this.onSetLevel;
    final onRevoke = this.onRevoke;
    final heldPermissions = this.heldPermissions;
    final onAddPermissions = this.onAddPermissions;
    final onSetPermissions = this.onSetPermissions;
    final onSendCopy = this.onSendCopy;
    final onSetPublished = this.onSetPublished;
    final onCopySite = this.onCopySite;
    final onCreateShareLink = this.onCreateShareLink;
    final onExtendShareLink = this.onExtendShareLink;
    final onRevokeShareLink = this.onRevokeShareLink;
    final onCopyShareLink = this.onCopyShareLink;
    final sharesSets = heldPermissions != null;
    final direct = [
      for (final grant in grants)
        if (!grant.isInherited) grant,
    ];
    final inherited = [
      for (final grant in grants)
        if (grant.isInherited) grant,
    ];
    // A load that failed has nothing to show but its reason.
    final hasAccess = canManage || grants.isNotEmpty;
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (onSendCopy != null) ...[
          SendCopySection(onSend: onSendCopy, isSending: isSendingCopy),
          SizedBox(height: tokens.spacingMd),
        ],
        if (error != null) ...[
          Text(error, style: TextStyle(color: tokens.error)),
          SizedBox(height: tokens.spacingSm),
        ],
        if (isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else if (hasAccess) ...[
          if (sharesSets && canManage && onAddPermissions != null) ...[
            AddPermissionGrantForm(
              principals: principals,
              heldPermissions: heldPermissions,
              busyKeys: busyKeys,
              onAdd: onAddPermissions,
            ),
            SizedBox(height: tokens.spacingMd),
          ] else if (!sharesSets && canManage && onAdd != null) ...[
            AddGrantForm(
              principals: principals,
              canGrantOwner: canGrantOwner,
              busyKeys: busyKeys,
              onAdd: onAdd,
            ),
            SizedBox(height: tokens.spacingMd),
          ],
          Text(sharesSets ? 'Members' : 'Who has access', style: heading),
          SizedBox(height: tokens.spacingXs),
          if (direct.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
              child: Text(
                'No one has access set on this item',
                style: TextStyle(color: tokens.mutedForeground),
              ),
            )
          else
            for (final grant in direct)
              if (sharesSets)
                PermissionGrantRow(
                  grant: grant,
                  heldPermissions: heldPermissions,
                  isBusy: busyKeys.contains(grant.principal.keySuffix),
                  canChange:
                      canManage &&
                      !lockedKeys.contains(grant.principal.keySuffix),
                  onSetPermissions: onSetPermissions == null
                      ? null
                      : (permissions) =>
                            onSetPermissions(grant.principal, permissions),
                  onRevoke: onRevoke == null
                      ? null
                      : () => onRevoke(grant.principal),
                )
              else
                GrantRow(
                  grant: grant,
                  isBusy: busyKeys.contains(grant.principal.keySuffix),
                  canGrantOwner: canGrantOwner,
                  canChange:
                      canManage &&
                      !lockedKeys.contains(grant.principal.keySuffix) &&
                      (grant.level != AccessLevel.owner || canGrantOwner),
                  onSetLevel: onSetLevel == null
                      ? null
                      : (level) => onSetLevel(grant.principal, level),
                  onRevoke: onRevoke == null
                      ? null
                      : () => onRevoke(grant.principal),
                ),
          if (inherited.isNotEmpty) ...[
            SizedBox(height: tokens.spacingMd),
            Text('Inherited access', style: heading),
            Text(
              'From a folder this is in. Change it on that folder.',
              key: const ValueKey('share_inherited_help'),
              style: TextStyle(color: tokens.mutedForeground),
            ),
            SizedBox(height: tokens.spacingXs),
            for (final grant in inherited) GrantRow(grant: grant),
          ],
          if (canManage &&
              onCreateShareLink != null &&
              onCopyShareLink != null &&
              onExtendShareLink != null &&
              onRevokeShareLink != null) ...[
            SizedBox(height: tokens.spacingMd),
            ShareLinkSection(
              links: shareLinks,
              isCreating: isCreatingShareLink,
              busyIds: busyShareLinkIds,
              onCreate: onCreateShareLink,
              onCopy: onCopyShareLink,
              onExtend: onExtendShareLink,
              onRevoke: onRevokeShareLink,
              copyUnavailableReason: copyUnavailableReason,
            ),
          ],
          if (canManage && onSetPublished != null && onCopySite != null) ...[
            SizedBox(height: tokens.spacingMd),
            PublishSection(
              siteUrl: siteUrl,
              onSetPublished: onSetPublished,
              onCopySite: onCopySite,
              isPublishing: isPublishing,
              copyUnavailableReason: copyUnavailableReason,
            ),
          ],
        ],
      ],
    );
  }
}
