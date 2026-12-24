import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/album_share_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the photo album share dialog for [albumId], titled with [albumName]
/// (#1952). Returns whether sharing changed while the dialog was open so the
/// caller can refresh the album sidebar.
Future<bool> showAlbumShareSheet(
  BuildContext context, {
  required int albumId,
  required String albumName,
  AlbumShareController? controller,
}) async {
  final ownedController = controller == null;
  final active =
      controller ??
      AlbumShareController(
        albumId: albumId,
        selfUsername: AppSettings.instance.username,
      );
  final message = ValueNotifier<String?>(null);
  var changed = false;
  unawaited(active.load());

  await showQuarkSheet<void>(
    context,
    title: 'Share $albumName',
    builder: (sheetContext) => ListenableBuilder(
      listenable: Listenable.merge([active, message]),
      builder: (sheetContext, _) {
        Future<void> run(Future<Object?> change, String action) async {
          final error = await change;
          if (!sheetContext.mounted) return;
          if (error == null) {
            changed = true;
            message.value = null;
          } else {
            message.value = Errors.message(error, action);
          }
        }

        final loadError = active.error;
        return AlbumShareSheet(
          shares: active.shares,
          people: active.availablePeople,
          busyUserIds: active.busyUserIds,
          isLoading: !active.hasLoaded && loadError == null,
          error:
              message.value ??
              (loadError == null
                  ? null
                  : Errors.message(loadError, 'load sharing')),
          onShare: (person, role) =>
              run(active.share(person.id, role), 'share the album'),
          onRevoke: (entry) =>
              run(active.revoke(entry.userId), 'stop sharing the album'),
        );
      },
    ),
  );

  message.dispose();
  if (ownedController) active.dispose();
  return changed;
}
