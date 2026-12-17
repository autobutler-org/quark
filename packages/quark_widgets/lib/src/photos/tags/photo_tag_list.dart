import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/photo_tag_item.dart';
import '../../theme/quark_tokens.dart';

/// The viewer's own tags, each with how many photos carry it, and buttons to
/// rename or remove it.
///
/// Both buttons only call out: the caller asks for the new name or confirms
/// the removal. [tags] should hold only the viewer's tags; a tag with an
/// owner name is listed without buttons, since only its owner changes it.
///
/// It is a column sized to its rows, for a sidebar or a scrolling page.
///
/// Key prefixes: `photo_tag_row_<id>` on each row, `photo_tag_rename_<id>` and
/// `photo_tag_remove_<id>` on its buttons, `photo_tag_list_empty` on the empty
/// state, and `photo_tag_list_error` on the error.
///
/// ```dart
/// PhotoTagList(
///   tags: controller.myTags,
///   isLoading: controller.isLoading,
///   error: controller.error,
///   onRename: (tag) => askForNewName(tag),
///   onRemove: (tag) => confirmRemove(tag),
/// );
/// ```
class PhotoTagList extends StatelessWidget {
  /// Creates the list over [tags].
  const PhotoTagList({
    required this.tags,
    required this.onRename,
    required this.onRemove,
    this.isLoading = false,
    this.error,
    this.itemSingular = 'photo',
    this.itemPlural = 'photos',
    this.emptyText = 'No tags yet. Tag a photo to find it again later.',
    super.key,
  });

  /// The viewer's tags, in the order they are listed.
  final List<PhotoTagItem> tags;

  /// Called with the tag whose rename button was tapped.
  final ValueChanged<PhotoTagItem> onRename;

  /// Called with the tag whose remove button was tapped.
  final ValueChanged<PhotoTagItem> onRemove;

  /// Whether the tags are loading. Shows a loader while there are none.
  final bool isLoading;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  /// Singular noun used in the count subtitle (for example `'photo'` or
  /// `'item'`).
  final String itemSingular;

  /// Plural noun used in the count subtitle (for example `'photos'` or
  /// `'items'`).
  final String itemPlural;

  /// Message shown when [tags] is empty and not loading.
  final String emptyText;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;

    if (error != null) {
      return Text(
        error,
        key: const ValueKey('photo_tag_list_error'),
        style: TextStyle(color: tokens.error),
      );
    }
    if (isLoading && tags.isEmpty) {
      return const Center(child: QuarkLoader(size: 20));
    }
    if (tags.isEmpty) {
      return Text(
        emptyText,
        key: const ValueKey('photo_tag_list_empty'),
        style: TextStyle(color: tokens.mutedForeground),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final tag in tags)
          ListTile(
            key: ValueKey('photo_tag_row_${tag.id}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(QuarkIcons.photo_tag),
            title: Text(tag.name, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              tag.count == 1 ? '1 $itemSingular' : '${tag.count} $itemPlural',
            ),
            trailing: tag.isOwn
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: ValueKey('photo_tag_rename_${tag.id}'),
                        tooltip: 'Rename tag',
                        icon: const Icon(QuarkIcons.edit_outlined),
                        onPressed: () => onRename(tag),
                      ),
                      IconButton(
                        key: ValueKey('photo_tag_remove_${tag.id}'),
                        tooltip: 'Remove tag',
                        icon: const Icon(QuarkIcons.delete_outline),
                        onPressed: () => onRemove(tag),
                      ),
                    ],
                  )
                : null,
          ),
      ],
    );
  }
}
