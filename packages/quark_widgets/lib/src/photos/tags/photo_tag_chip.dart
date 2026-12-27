import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/photo_tag_item.dart';

/// One tag on a photo, as a chip.
///
/// The viewer's own tag shows its name, and with [onRemove] a remove button.
/// Another account's tag also names its owner ("beach · sam") and never offers
/// remove, whatever [onRemove] is: only the owner changes a tag.
///
/// Key prefixes: `photo_tag_chip_<id>` on the chip and
/// `photo_tag_chip_remove_<id>` on its remove button.
///
/// ```dart
/// PhotoTagChip(
///   tag: tag,
///   onRemove: () => controller.removeTag(tag),
/// );
/// ```
class PhotoTagChip extends StatelessWidget {
  /// Creates the chip for [tag].
  const PhotoTagChip({required this.tag, this.onRemove, super.key});

  /// The tag to show.
  final PhotoTagItem tag;

  /// Called when the remove button is tapped. Null, or a tag the viewer does
  /// not own, hides the button.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final ownerName = tag.ownerName;
    final removable = tag.isOwn && onRemove != null;

    return Chip(
      key: ValueKey('photo_tag_chip_${tag.id}'),
      avatar: const Icon(QuarkIcons.photo_tag, size: 16),
      label: Text(
        ownerName == null ? tag.name : '${tag.name} · $ownerName',
        overflow: TextOverflow.ellipsis,
      ),
      deleteIcon: removable
          ? MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Icon(
                QuarkIcons.close,
                key: ValueKey('photo_tag_chip_remove_${tag.id}'),
                size: 16,
              ),
            )
          : null,
      deleteButtonTooltipMessage: 'Remove tag',
      onDeleted: removable ? onRemove : null,
    );
  }
}
