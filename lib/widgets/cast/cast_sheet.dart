import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/cast_controller.dart';
import 'package:quark/models/slideshow_photo.dart';
import 'package:quark/pages/cast_remote_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The sheet a Cast button opens (#4191): pick a TV and [photos] show on it,
/// or go back to the remote of the cast already running.
///
/// Pops true once there is a remote to open. Open it with [CastSheet.open],
/// which opens the remote too.
class CastSheet extends StatelessWidget {
  const CastSheet({
    super.key,
    required this.controller,
    required this.photos,
    required this.startIndex,
    required this.intervalSeconds,
  });

  /// The app's casts.
  final CastController controller;

  /// What to show, in order. The ones a TV cannot show are left out.
  final List<SlideshowPhoto> photos;

  /// The place in [photos] to begin at.
  final int startIndex;

  /// Seconds each photo shows.
  final int intervalSeconds;

  /// Asks which TV to show [photos] on, starts the cast, and opens its remote.
  /// Returns once the remote closes, or the sheet does with nothing picked.
  static Future<void> open(
    BuildContext context, {
    required List<SlideshowPhoto> photos,
    int startIndex = 0,
    int intervalSeconds = CastController.defaultIntervalSeconds,
  }) async {
    final controller = CastController.instance..clearStartError();
    final casting = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (_) => CastSheet(
        controller: controller,
        photos: photos,
        startIndex: startIndex,
        intervalSeconds: intervalSeconds,
      ),
    );
    if (casting != true || !context.mounted) return;
    await CastRemotePage.open(context, controller: controller);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) => CastTargetPicker(
        targets: controller.targets,
        startingId: controller.startingId,
        castingTo: controller.current?.targetName,
        error: controller.startError == null
            ? null
            : Errors.message(controller.startError, 'cast to the TV'),
        onOpenRemote: () => Navigator.of(context).pop(true),
        onSelected: (id) async {
          final started = await controller.start(
            id,
            photos: photos,
            startIndex: startIndex,
            intervalSeconds: intervalSeconds,
          );
          if (started && context.mounted) Navigator.of(context).pop(true);
        },
      ),
    ),
  );
}
