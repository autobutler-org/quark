import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/section.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Tags section of the photo viewer's info panel (#3567): every
/// account's tags on the photo as chips, another account's read-only with
/// its owner's name, and an "Edit tags" button for the viewer's own.
///
/// The chips here never remove; editing happens in the tag editor that
/// [onEdit] opens.
///
/// Keys: `PhotoTagChip`'s prefixes, `photo_info_tags_empty` on the no-tags
/// line, `photo_info_tags_error` on the error, and `photo_info_edit_tags` on
/// the button.
///
/// ```dart
/// PhotoTagsSection(
///   tags: controller.photoTagItems,
///   onEdit: openTagEditor,
/// );
/// ```
class PhotoTagsSection extends StatelessWidget {
  /// Creates the section over [tags].
  const PhotoTagsSection({
    required this.tags,
    this.error,
    this.onEdit,
    super.key,
  });

  /// Every account's tags on the photo.
  final List<PhotoTagItem> tags;

  /// A user-facing message for tags that would not load, or null.
  final String? error;

  /// Opens the tag editor. Null leaves the button out.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    const muted = TextStyle(color: Colors.white70, fontSize: 13);
    return Section(
      title: 'Tags',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: error != null
              ? Text(
                  error,
                  key: const ValueKey('photo_info_tags_error'),
                  style: muted,
                )
              : tags.isEmpty
              ? const Text(
                  'No tags yet.',
                  key: ValueKey('photo_info_tags_empty'),
                  style: muted,
                )
              : Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [for (final tag in tags) PhotoTagChip(tag: tag)],
                ),
        ),
        if (onEdit case final onEdit?)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: TextButton.icon(
              key: const ValueKey('photo_info_edit_tags'),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              icon: const Icon(QuarkIcons.photo_tag, size: 18),
              label: const Text('Edit tags'),
              onPressed: onEdit,
            ),
          ),
      ],
    );
  }
}
