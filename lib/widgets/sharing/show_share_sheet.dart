import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/share_controller.dart';
import 'package:quark/controllers/share_links_controller.dart';
import 'package:quark/controllers/share_target.dart';
import 'package:quark/controllers/site_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the share sheet for the file or folder at [relPath] on the device
/// [deviceSerial], titled with its [name] (#1911).
///
/// On a device with a system share menu ([canSendCopy]), the sheet also sends
/// the file itself to another app, for someone outside the Quark (#5873). A
/// photo whose location could not be removed asks first.
///
/// With [isFolder], the copy goes out as a zip, and the sheet also publishes
/// the folder as a website (#1754).
Future<void> showShareSheet(
  BuildContext context, {
  required String deviceSerial,
  required String relPath,
  required String name,
  bool isFolder = false,
}) => showShareSheetFor(
  context,
  target: PathShareTarget(deviceSerial: deviceSerial, relPath: relPath),
  name: name,
  site: isFolder
      ? SiteController(deviceSerial: deviceSerial, relPath: relPath)
      : null,
  shareLinks: ShareLinksController(
    deviceSerial: deviceSerial,
    relPath: relPath,
    selfUsername: AppSettings.instance.username,
  ),
  sendCopy: canSendCopy
      ? (sheetContext, origin) => sendFileCopy(
          path: relPath,
          serial: deviceSerial.isEmpty ? null : deviceSerial,
          name: _sentName(relPath, isFolder: isFolder),
          origin: origin,
          confirmKeepLocation: () => confirmDestructive(
            sheetContext,
            title: 'Send $name with its location?',
            body:
                'Location could not be removed from this file type, so '
                'whoever gets the copy can see where it was taken.',
            keyPrefix: 'send_copy_location',
            confirmLabel: 'Send',
            destructive: false,
          ),
        )
      : null,
);

/// What the item at [relPath] is called when it is sent: its own name, not the
/// sheet's title, which Slides shows without the extension the other app needs.
String _sentName(String relPath, {required bool isFolder}) {
  final fileName = trimTrailingSlashes(relPath).split('/').last;
  return isFolder ? '$fileName.zip' : fileName;
}

/// Opens the share sheet for [target], a path or a chat channel (#2422),
/// titled with its [name].
///
/// A [ShareController] lives as long as the sheet is open. A refusal shows in
/// the sheet, where a snack bar would be hidden under it. Removing an owner,
/// or giving an owner a lower level, asks first: with no other owner left,
/// only admins can change who has access. A channel shares permission sets
/// instead, and taking `read_messages` away from someone who had it, by
/// removing them or changing their set, warns first that the key will
/// rotate and that they keep what they already downloaded.
///
/// With [sendCopy], the sheet also offers to send a copy outside the Quark:
/// it is called with the sheet's context and the button's bounds, and
/// answers why it failed, or null, which the sheet shows like a refusal.
///
/// With [site], the sheet also publishes a folder as a website, once the Quark
/// has said whether it is. The sheet disposes it.
Future<void> showShareSheetFor(
  BuildContext context, {
  required ShareTarget target,
  required String name,
  Future<Object?> Function(BuildContext sheetContext, Rect origin)? sendCopy,
  SiteController? site,
  ShareLinksController? shareLinks,
}) async {
  final settings = AppSettings.instance;
  final controller = ShareController(
    target: target,
    selfUsername: settings.username,
    isAdmin: settings.isAdmin.value,
  );
  final message = ValueNotifier<String?>(null);
  final sendingCopy = ValueNotifier<bool>(false);
  unawaited(controller.load());
  unawaited(site?.load());
  unawaited(shareLinks?.load());

  await showQuarkSheet<void>(
    context,
    title: 'Share $name',
    builder: (sheetContext) => ListenableBuilder(
      listenable: Listenable.merge([
        controller,
        message,
        sendingCopy,
        site,
        shareLinks,
      ]),
      builder: (sheetContext, _) {
        Future<void> report(Future<Object?> change, String action) async {
          final error = await change;
          if (!sheetContext.mounted) return;
          message.value = error == null ? null : Errors.message(error, action);
        }

        // The share form and a row's level both land here, so neither
        // demotes an owner without asking.
        Future<void> setLevel(
          PrincipalItem principal,
          AccessLevel level,
          String action,
        ) async {
          if (controller.losesOwnership(principal, level) &&
              !await _confirmOwnerChange(
                sheetContext,
                principal: principal,
                itemName: name,
                removing: false,
              )) {
            return;
          }
          await report(controller.share(principal, level), action);
        }

        // A row's set and the add form both land here, so neither takes a
        // key away without a warning.
        Future<void> setPermissions(
          PrincipalItem principal,
          Set<ChatPermission> permissions,
          String action,
        ) async {
          if (controller.losesKey(principal, permissions) &&
              !await _confirmKeyRotation(
                sheetContext,
                principal: principal,
                itemName: name,
                removing: false,
              )) {
            return;
          }
          await report(
            controller.sharePermissions(principal, permissions),
            action,
          );
        }

        final loadError = controller.error;
        return ShareSheet(
          grants: controller.grants,
          principals: controller.principals,
          canManage: controller.canManage,
          canGrantOwner: controller.canGrantOwner,
          lockedKeys: controller.lockedKeys,
          busyKeys: controller.busyKeys,
          isLoading: !controller.hasLoaded && loadError == null,
          error:
              message.value ??
              (loadError == null
                  ? null
                  : Errors.message(loadError, 'load sharing')),
          onAdd: (principal, level) => setLevel(principal, level, 'share this'),
          onSetLevel: (principal, level) =>
              setLevel(principal, level, 'change access'),
          heldPermissions: controller.heldPermissions,
          onAddPermissions: (principal, permissions) =>
              setPermissions(principal, permissions, 'add them'),
          onSetPermissions: (principal, permissions) =>
              setPermissions(principal, permissions, 'change permissions'),
          onSendCopy: sendCopy == null
              ? null
              : (origin) async {
                  sendingCopy.value = true;
                  final error = await sendCopy(sheetContext, origin);
                  if (!sheetContext.mounted) return;
                  sendingCopy.value = false;
                  message.value = error == null
                      ? null
                      : Errors.message(error, 'send a copy');
                },
          isSendingCopy: sendingCopy.value,
          siteUrl: site?.url?.toString(),
          onSetPublished: site == null || !site.hasLoaded
              ? null
              : (published) => report(
                  site.setPublished(published),
                  published ? 'publish the folder' : 'take the website down',
                ),
          isPublishing: site?.isBusy ?? false,
          onCopySite: (url) => copyToClipboard(sheetContext, url),
          copyUnavailableReason: clipboardUnavailableReason,
          shareLinks: shareLinks?.toItems() ?? const [],
          isCreatingShareLink: shareLinks?.isCreating ?? false,
          busyShareLinkIds: shareLinks?.busyIds ?? const {},
          onCreateShareLink: shareLinks == null
              ? null
              : (expiry, password) async {
                  final result = await shareLinks.create(
                    expiry: expiry,
                    password: password,
                  );
                  if (!sheetContext.mounted) return;
                  message.value = result.error == null
                      ? null
                      : Errors.message(result.error, 'create the share link');
                },
          onExtendShareLink: shareLinks == null
              ? null
              : (id, expiry) => report(
                  shareLinks.extend(id, expiry),
                  'extend the share link',
                ),
          onRevokeShareLink: shareLinks == null
              ? null
              : (id) async {
                  final confirmed = await confirmDestructive(
                    sheetContext,
                    title: 'Remove this share link?',
                    body:
                        'Anyone who has this link will no longer be able to '
                        'open $name.',
                    keyPrefix: 'revoke_share_link',
                    confirmLabel: 'Remove',
                  );
                  if (!confirmed || !sheetContext.mounted) return;
                  await report(shareLinks.revoke(id), 'remove the share link');
                },
          onCopyShareLink: shareLinks == null
              ? null
              : (url) => copyToClipboard(sheetContext, url),
          onRevoke: (principal) async {
            // A channel warns about its key, a path about its owners.
            final confirmed = controller.heldPermissions != null
                ? !controller.losesKey(principal, null) ||
                      await _confirmKeyRotation(
                        sheetContext,
                        principal: principal,
                        itemName: name,
                        removing: true,
                      )
                : !controller.losesOwnership(principal, null) ||
                      await _confirmOwnerChange(
                        sheetContext,
                        principal: principal,
                        itemName: name,
                        removing: true,
                      );
            if (!confirmed) return;
            await report(controller.revoke(principal), 'remove access');
          },
        );
      },
    ),
  );

  message.dispose();
  sendingCopy.dispose();
  controller.dispose();
  site?.dispose();
  shareLinks?.dispose();
}

/// Warns before [principal] loses `read_messages` on channel [itemName], by
/// being removed or by a new set: the key rotates, and what they already
/// downloaded stays with them. True when confirmed.
Future<bool> _confirmKeyRotation(
  BuildContext context, {
  required PrincipalItem principal,
  required String itemName,
  required bool removing,
}) async {
  final who = principal.name;
  return confirmDestructive(
    context,
    title: removing
        ? 'Remove $who from $itemName?'
        : 'Stop $who reading $itemName?',
    body:
        "The channel's key will change, so $who can't read anything posted "
        'from now on. They keep whatever they already downloaded.',
    keyPrefix: 'rotate_key',
    confirmLabel: removing ? 'Remove' : 'Change',
  );
}

/// Asks before [principal] stops being an owner of [itemName], by removing
/// their access or by giving them a lower level. True when confirmed.
Future<bool> _confirmOwnerChange(
  BuildContext context, {
  required PrincipalItem principal,
  required String itemName,
  required bool removing,
}) async {
  final who = principal.name;
  return confirmDestructive(
    context,
    title: removing ? "Remove $who's access?" : 'Stop $who being an owner?',
    body:
        '$who is an owner of $itemName. If no other owner is left, only '
        'admins can change who has access to it.',
    keyPrefix: removing ? 'revoke_owner' : 'demote_owner',
    confirmLabel: removing ? 'Remove' : 'Change',
  );
}
