import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_location_controller.dart';
import 'package:quark/services/photo_location_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the location editor for [photos] (#4175): type a position to set,
/// remove the location, or revert to each file's own. It completes with
/// whether a change landed, and closes only then; a refusal stays in the
/// open dialog, worded by `Errors`.
///
/// [latitude] and [longitude] fill the field, for one photo with a location.
/// [canRemove] and [canRevert] offer those buttons. [changeLocation] is the
/// Quark unless a test passes a fake.
Future<bool> showPhotoLocationDialog(
  BuildContext context, {
  required List<({String serial, String relPath})> photos,
  double? latitude,
  double? longitude,
  bool canRemove = true,
  bool canRevert = true,
  ChangePhotoLocation changeLocation = PhotoLocationService.change,
}) async {
  final controller = PhotoLocationController(
    photos: photos,
    changeLocation: changeLocation,
  );
  final count = photos.length;
  try {
    final changed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        Future<void> apply(
          PhotoLocationChange change, {
          double? latitude,
          double? longitude,
        }) async {
          final done = await controller.apply(
            change,
            latitude: latitude,
            longitude: longitude,
          );
          if (done && ctx.mounted) Navigator.of(ctx).pop(true);
        }

        return ListenableBuilder(
          listenable: controller,
          builder: (ctx, _) {
            final error = controller.error;
            return PhotoLocationDialog(
              title: count == 1 ? 'Location' : 'Location of $count photos',
              latitude: latitude,
              longitude: longitude,
              isSubmitting: controller.isSubmitting,
              error: error == null
                  ? null
                  : Errors.message(error, 'change the location'),
              onSet: (p) => apply(
                PhotoLocationChange.set,
                latitude: p.latitude,
                longitude: p.longitude,
              ),
              onRemove: canRemove
                  ? () => apply(PhotoLocationChange.remove)
                  : null,
              onRevert: canRevert
                  ? () => apply(PhotoLocationChange.revert)
                  : null,
              onCancel: () => Navigator.of(ctx).pop(false),
            );
          },
        );
      },
    );
    return changed ?? false;
  } finally {
    controller.dispose();
  }
}
