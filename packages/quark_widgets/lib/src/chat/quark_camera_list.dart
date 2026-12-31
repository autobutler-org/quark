import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// The cameras a voice room can use (#5845), with a check beside the one in
/// use.
///
/// It is as tall as its rows and does not scroll by itself, so it goes in a
/// `QuarkSheet` or another scroll view.
///
/// Key prefixes: `camera_list` on the list, and `camera_<id>` on each camera.
///
/// ```dart
/// QuarkCameraList(
///   cameras: [(id: 'usb', name: 'USB camera')],
///   selectedId: controller.cameraId,
///   onSelected: controller.chooseCamera,
/// );
/// ```
class QuarkCameraList extends StatelessWidget {
  /// Creates the list of [cameras], with [selectedId] checked.
  const QuarkCameraList({
    required this.cameras,
    required this.selectedId,
    required this.onSelected,
    super.key,
  });

  /// The cameras the system lists, in the order to show them.
  final List<({String id, String name})> cameras;

  /// The id of the camera in use, or null when it isn't known.
  final String? selectedId;

  /// Called with the id of the camera picked.
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      key: const ValueKey('camera_list'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (:id, :name) in cameras)
          ListTile(
            key: ValueKey('camera_$id'),
            selected: id == selectedId,
            selectedColor: tokens.primary,
            title: Text(name),
            trailing: id == selectedId
                ? Icon(QuarkIcons.check, color: tokens.primary)
                : null,
            onTap: () => onSelected(id),
          ),
      ],
    );
  }
}
