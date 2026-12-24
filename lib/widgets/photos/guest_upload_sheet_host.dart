import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/guest_upload_controller.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the write-only guest upload link dialog for [albumId], titled with
/// [albumName] (#4183). Returns whether any link was created, extended, or
/// removed while the sheet was open.
Future<bool> showGuestUploadSheet(
  BuildContext context, {
  required int albumId,
  required String albumName,
  GuestUploadController? controller,
}) async {
  final ownedController = controller == null;
  final active = controller ?? GuestUploadController(albumId: albumId);
  final message = ValueNotifier<String?>(null);
  var changed = false;
  unawaited(active.load());

  await showQuarkSheet<void>(
    context,
    title: 'Guest upload link for $albumName',
    builder: (sheetContext) => ListenableBuilder(
      listenable: Listenable.merge([active, message]),
      builder: (sheetContext, _) {
        Future<void> report(Future<Object?> change, String action) async {
          final error = await change;
          if (!sheetContext.mounted) return;
          if (error == null) {
            changed = true;
            message.value = null;
          } else {
            message.value = Errors.guestUpload(error, action);
          }
        }

        final loadError = active.error;
        return GuestUploadSheet(
          links: active.toItems(),
          defaultFolder: active.defaultFolder,
          isLoading: !active.hasLoaded && loadError == null,
          isCreating: active.isCreating,
          busyIds: active.busyIds,
          error:
              message.value ??
              (loadError == null
                  ? null
                  : Errors.guestUpload(loadError, 'load guest upload links')),
          copyUnavailableReason: clipboardUnavailableReason,
          onCreate: (expiry, folderPath, limit) async {
            final result = await active.create(
              expiry: expiry,
              relPath: folderPath,
              limit: limit,
            );
            if (!sheetContext.mounted) return;
            if (result.error == null) {
              changed = true;
              message.value = null;
            } else {
              message.value = Errors.guestUpload(
                result.error,
                'create the upload link',
              );
            }
          },
          onCopy: (url) => copyToClipboard(sheetContext, url),
          onExtend: (id, expiry) =>
              report(active.extend(id, expiry), 'extend the upload link'),
          onRevoke: (id) async {
            final confirmed = await confirmDestructive(
              sheetContext,
              title: 'Remove this upload link?',
              body:
                  'Anyone who has this link will no longer be able to add '
                  'photos to $albumName. Photos already added will stay.',
              keyPrefix: 'revoke_guest_upload_link',
              confirmLabel: 'Remove',
            );
            if (!confirmed || !sheetContext.mounted) return;
            await report(active.revoke(id), 'remove the upload link');
          },
        );
      },
    ),
  );

  message.dispose();
  if (ownedController) active.dispose();
  return changed;
}
