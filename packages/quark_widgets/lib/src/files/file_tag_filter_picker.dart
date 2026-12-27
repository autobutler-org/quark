import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/photo_tag_item.dart';
import '../theme/quark_tokens.dart';

/// The sheet body for choosing tags to narrow the Files listing (#337).
///
/// Each of the viewer's own tags is shown as a toggleable chip with its item
/// count. Tapping a chip calls [onTagToggled] with the tag and whether it is
/// now chosen. Every chosen tag must match (AND). Tags owned by another
/// account are omitted because another account's tags never filter files.
///
/// When [onManageTags] is given, a "Manage tags" button appears underneath for
/// renaming or removing tags. All selection state lives in the caller through
/// [selectedTagIds].
///
/// Show it with `showQuarkSheet`, which gives it a height cap and scrolling.
///
/// Key prefixes: `file_tag_filter_picker_tag_<id>` on each tag chip,
/// `file_tag_filter_picker_manage` on the manage button,
/// `file_tag_filter_picker_empty` on the no-tags message, and
/// `file_tag_filter_picker_error` on the error line.
///
/// ```dart
/// FileTagFilterPicker(
///   tags: controller.tagItems,
///   selectedTagIds: {for (final id in selectedTagIds) '$id'},
///   isLoading: !controller.hasLoaded,
///   onTagToggled: (tag, on) => toggleTag(tag.id, on),
///   onManageTags: openTagManager,
/// );
/// ```
class FileTagFilterPicker extends StatelessWidget {
  /// Creates the file tag filter picker over [tags].
  const FileTagFilterPicker({
    required this.tags,
    required this.selectedTagIds,
    required this.onTagToggled,
    this.onManageTags,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The viewer's tags, in the order they are offered.
  final List<PhotoTagItem> tags;

  /// The [PhotoTagItem.id]s of the tags currently chosen.
  final Set<String> selectedTagIds;

  /// Called with a tag whose chip was tapped and whether it is now chosen.
  final void Function(PhotoTagItem tag, bool selected) onTagToggled;

  /// Opens the sheet to rename and remove tags. Null omits the button.
  final VoidCallback? onManageTags;

  /// Whether tags are still loading. Shows a loader when [tags] is empty.
  final bool isLoading;

  /// A user-facing message for a load failure, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final own = [
      for (final tag in tags)
        if (tag.isOwn) tag,
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null)
          Text(
            error,
            key: const ValueKey('file_tag_filter_picker_error'),
            style: TextStyle(color: tokens.error),
          )
        else if (isLoading && own.isEmpty)
          const Center(child: QuarkLoader(size: 20))
        else if (own.isEmpty)
          Text(
            "No tags yet. Open a file's menu and choose Tags to add one.",
            key: const ValueKey('file_tag_filter_picker_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          )
        else ...[
          Text(
            'Choose one or more tags to find matching files.',
            style: TextStyle(color: tokens.mutedForeground),
          ),
          SizedBox(height: tokens.spacingSm),
          Wrap(
            spacing: tokens.spacingXs,
            runSpacing: tokens.spacingXs,
            children: [
              for (final tag in own)
                FilterChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('file_tag_filter_picker_tag_${tag.id}'),
                  avatar: const Icon(QuarkIcons.photo_tag, size: 16),
                  label: Text(
                    tag.count > 0 ? '${tag.name} (${tag.count})' : tag.name,
                    overflow: TextOverflow.ellipsis,
                  ),
                  selected: selectedTagIds.contains(tag.id),
                  onSelected: (selected) => onTagToggled(tag, selected),
                ),
            ],
          ),
        ],
        if (onManageTags case final onManageTags?) ...[
          SizedBox(height: tokens.spacingMd),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('file_tag_filter_picker_manage'),
              icon: const Icon(QuarkIcons.edit_outlined, size: 18),
              label: const Text('Manage tags'),
              onPressed: onManageTags,
            ),
          ),
        ],
      ],
    );
  }
}
