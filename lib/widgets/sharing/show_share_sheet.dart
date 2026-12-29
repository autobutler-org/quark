import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/send_copy_controller.dart';
import 'package:quark/controllers/share_controller.dart';
import 'package:quark/controllers/share_links_controller.dart';
import 'package:quark/controllers/share_target.dart';
import 'package:quark/controllers/site_controller.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/sharing_service.dart';
import 'package:quark/utils/browser_sending.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the share sheet for the file or folder at [relPath] on the device
/// [deviceSerial], titled with its [name] (#1911).
///
/// The sheet also sends the file itself to another app, for someone outside
/// the Quark (#5873). Where no share menu takes a file, it copies the file to
/// paste on Linux, and saves it to attach by hand in a browser. A
/// file whose location cannot be removed says so under the button; one that
/// turns out to have kept it unannounced asks first.
///
/// A Quark document, spreadsheet or presentation goes out as a file anyone can
/// open ([CopyFormat], #5875), and a chip under the button changes which.
///
/// With [isFolder], the copy goes out as a zip, and the sheet also publishes
/// the folder as a website (#1754).
Future<void> showShareSheet(
  BuildContext context, {
  required String deviceSerial,
  required String relPath,
  required String name,
  bool isFolder = false,
}) {
  final sentName = _sentName(relPath, isFolder: isFolder);
  final keepsLocation =
      !isFolder &&
      carriesLocation(sentName) &&
      !(AppSettings.instance.downloadStrip.location &&
          canRemoveLocation(sentName));
  return showShareSheetFor(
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
    sendCopy: SendCopyController(
      path: relPath,
      serial: deviceSerial.isEmpty ? null : deviceSerial,
      name: sentName,
      route: _sendRoute,
      confirmKeepLocation: () async =>
          keepsLocation ||
          !context.mounted ||
          await confirmDestructive(
            context,
            title: 'Send $name with its location?',
            body:
                'Location could not be removed from this file type, so '
                'whoever gets the copy can see where it was taken.',
            keyPrefix: 'send_copy_location',
            confirmLabel: 'Send',
            destructive: false,
          ),
    ),
    // The Quark has to build a folder's zip, which is work nobody asked for
    // yet.
    preparesCopy: !isFolder,
    sendNote: keepsLocation ? 'May include where it was taken' : null,
  );
}

/// How this device gets a file to another app.
SendRoute get _sendRoute => browserOnlySaves
    ? SendRoute.save
    : browserSending == null && !hasFileShareMenu
    ? SendRoute.clipboard
    : SendRoute.shareMenu;

/// What the send button says when it does something else than open the share
/// menu, or null.
String? _sendLabel(SendCopyController? send) => switch (send) {
  SendCopyController(route: SendRoute.save) => 'Save a copy to send',
  SendCopyController(route: SendRoute.clipboard) => 'Copy it to send',
  SendCopyController(outcome: SendOutcome.ready) => 'Choose an app',
  _ => null,
};

/// Sends copies of the [files] picked in a selection, [title] naming them, such
/// as "Send 5 photos" (#5898).
///
/// Nobody has to press anything more: the fetching starts as the sheet opens,
/// with its progress and Cancel, then the share menu takes over and the sheet
/// closes. It stays where there is something to read or tap: a failure, a
/// browser that wants another tap, or a device with no share menu.
Future<void> showSendSheet(
  BuildContext context, {
  required String title,
  required List<({String deviceSerial, String relPath, bool isFolder})> files,
}) async {
  final send = SendCopyController.several(
    items: [
      for (final file in files)
        (
          path: file.relPath,
          serial: file.deviceSerial.isEmpty ? null : file.deviceSerial,
          name: _sentName(file.relPath, isFolder: file.isFolder),
          isFolder: file.isFolder,
        ),
    ],
    route: _sendRoute,
    confirmKeepLocation: () async =>
        !context.mounted ||
        await confirmDestructive(
          context,
          title: 'Send them with their location?',
          body:
              'Location could not be removed from some of these files, so '
              'whoever gets them can see where they were taken.',
          keyPrefix: 'send_copy_location',
          confirmLabel: 'Send',
          destructive: false,
        ),
  );
  final error = ValueNotifier<Object?>(null);
  final content = GlobalKey();
  final navigator = Navigator.of(context);
  var open = true;

  Future<void> run(Rect origin) async {
    final failure = await send.send(origin);
    if (!open) return;
    error.value = failure;
    if (failure == null && send.wentOut) navigator.pop();
  }

  WidgetsBinding.instance.addPostFrameCallback((_) {
    // An iPad points its share menu at the sheet.
    final box = content.currentContext?.findRenderObject();
    unawaited(
      run(
        box is RenderBox && box.hasSize
            ? box.localToGlobal(Offset.zero) & box.size
            : Rect.zero,
      ),
    );
  });
  await showQuarkSheet<void>(
    context,
    title: title,
    builder: (_) => ListenableBuilder(
      key: content,
      listenable: Listenable.merge([send, error]),
      builder: (_, _) => QuickShareSheet(
        error: switch (error.value) {
          null => null,
          final failure => Errors.message(failure, 'send them'),
        },
        onSend: run,
        isSending: send.isSending,
        sendProgress: send.progress,
        onCancelSend: send.canCancel ? send.cancel : null,
        sendLabel: send.route == SendRoute.clipboard
            ? 'Copy them to send'
            : send.route == SendRoute.save
            ? 'Save copies to send'
            : _sendLabel(send),
        sendNote: switch (send.outcome) {
          SendOutcome.ready => 'They’re ready. Tap once more to choose an app.',
          SendOutcome.copied => 'Copied. Paste them into your email or chat.',
          SendOutcome.saved =>
            'Saved to this device. Attach them to your message from there.',
          null => null,
        },
      ),
    ),
  );
  open = false;
  send.dispose();
  error.dispose();
}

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
/// A path opens as a [QuickShareSheet]: a tap on someone's face lets them view
/// it, with an Undo, and every finer control folds under Manage access. A
/// channel opens on the full controls.
///
/// With [sendCopy], the sheet also offers to send a copy outside the Quark,
/// with [sendNote] under the button, and shows why one failed like a refusal.
/// With [preparesCopy] a small file is fetched as the sheet opens. The sheet
/// disposes [sendCopy], which stops a copy still on its way.
///
/// With [site], the sheet also publishes a folder as a website, once the Quark
/// has said whether it is. The sheet disposes it.
Future<void> showShareSheetFor(
  BuildContext context, {
  required ShareTarget target,
  required String name,
  SendCopyController? sendCopy,
  bool preparesCopy = false,
  String? sendNote,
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
  final managing = ValueNotifier<bool>(false);
  final justShared = ValueNotifier<PrincipalItem?>(null);
  unawaited(controller.load());
  if (preparesCopy) unawaited(sendCopy?.prepare());
  unawaited(site?.load());
  unawaited(shareLinks?.load());

  await showQuarkSheet<void>(
    context,
    title: 'Share $name',
    builder: (sheetContext) => ListenableBuilder(
      listenable: Listenable.merge([
        controller,
        message,
        sendCopy,
        managing,
        justShared,
        site,
        shareLinks,
      ]),
      builder: (sheetContext, _) {
        Future<bool> report(Future<Object?> change, String action) async {
          final error = await change;
          if (!sheetContext.mounted) return false;
          message.value = error == null ? null : Errors.message(error, action);
          return error == null;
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
        final error =
            message.value ??
            (loadError == null
                ? null
                : Errors.message(loadError, 'load sharing'));
        final isPath = controller.heldPermissions == null;
        final access = ShareSheet(
          grants: controller.grants,
          principals: controller.principals,
          canManage: controller.canManage,
          canGrantOwner: controller.canGrantOwner,
          lockedKeys: controller.lockedKeys,
          busyKeys: controller.busyKeys,
          isLoading: !controller.hasLoaded && loadError == null,
          error: isPath ? null : error,
          onAdd: (principal, level) => setLevel(principal, level, 'share this'),
          onSetLevel: (principal, level) =>
              setLevel(principal, level, 'change access'),
          heldPermissions: controller.heldPermissions,
          onAddPermissions: (principal, permissions) =>
              setPermissions(principal, permissions, 'add them'),
          onSetPermissions: (principal, permissions) =>
              setPermissions(principal, permissions, 'change permissions'),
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
        if (!isPath) return access;

        // Someone who may not manage sharing can still send the file, so
        // that refusal is only worth reading when there is nothing else.
        final onlySends =
            sendCopy != null && loadError is SharingRefusedException;
        final shared = justShared.value;
        return QuickShareSheet(
          people: controller.people,
          sharedKeys: controller.sharedKeys,
          busyKeys: controller.busyKeys,
          isLoading: !controller.hasLoaded && loadError == null,
          error: onlySends ? message.value : error,
          onShare: controller.canManage
              ? (person) async {
                  justShared.value = null;
                  if (await report(
                    controller.share(person, AccessLevel.read),
                    'share this',
                  )) {
                    justShared.value = person;
                  }
                }
              : null,
          justShared:
              shared != null && controller.sharedKeys.contains(shared.keySuffix)
              ? shared
              : null,
          onUndo: shared == null
              ? null
              : () async {
                  if (await report(controller.revoke(shared), 'undo that')) {
                    justShared.value = null;
                  }
                },
          onSend: sendCopy == null
              ? null
              : (origin) => report(sendCopy.send(origin), 'send it'),
          isSending: sendCopy?.isSending ?? false,
          sendProgress: sendCopy?.progress,
          onCancelSend: sendCopy != null && sendCopy.canCancel
              ? sendCopy.cancel
              : null,
          sendLabel: _sendLabel(sendCopy),
          sendNote: switch (sendCopy?.outcome) {
            SendOutcome.ready => 'It’s ready. Tap once more to choose an app.',
            SendOutcome.copied => 'Copied. Paste it into your email or chat.',
            SendOutcome.saved =>
              'Saved to this device. Attach it to your message from there.',
            null when sendCopy != null && sendCopy.pdfMissesCharacters =>
              switch (sendCopy.format) {
                CopyFormat.pdf => 'Some characters won’t show in the PDF.',
                CopyFormat.word => 'A PDF can’t show some of its characters.',
                _ => sendNote,
              },
            null => sendNote,
          },
          sendFormat: sendCopy?.format == null
              ? null
              : QuarkChoiceMenu<CopyFormat>(
                  keyPrefix: 'share_send_format',
                  icon: QuarkIcons.insert_drive_file_outlined,
                  label: 'As ${sendCopy!.format!.label}',
                  tooltip: 'What they get',
                  options: [
                    for (final format in sendCopy.formats)
                      (
                        id: format.name,
                        label: format.choiceLabel,
                        value: format,
                      ),
                  ],
                  selected: sendCopy.format!,
                  onChanged: (format) {
                    sendCopy.setFormat(format);
                    if (preparesCopy) unawaited(sendCopy.prepare());
                  },
                ),
          onManage: controller.hasLoaded
              ? () => managing.value = !managing.value
              : null,
          isManaging: managing.value,
          managePanel: access,
        );
      },
    ),
  );

  message.dispose();
  sendCopy?.dispose();
  managing.dispose();
  justShared.dispose();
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
