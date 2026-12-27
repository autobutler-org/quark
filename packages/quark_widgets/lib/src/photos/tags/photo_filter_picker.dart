import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/photo_tag_item.dart';
import '../../theme/quark_tokens.dart';

/// The sheet body for choosing what narrows the photos on show: favorites,
/// and any of the viewer's own tags.
///
/// Each choice is a chip that is on or off. Turning the favorites chip calls
/// [onFavoritesChanged]; turning a tag's chip calls [onTagToggled] with the
/// tag and whether it is now chosen. Everything chosen ANDs: a photo shows
/// when it is a favorite (if asked) and carries every chosen tag. [tags]
/// should be the viewer's own; a tag with an owner name is left out, since
/// another account's tags never filter.
///
/// [onManageTags], when given, adds a "Manage tags" button for renaming and
/// removing tags. Nothing is held here: what is chosen comes in through
/// [favorites] and [selectedTagIds].
///
/// Show it with `showQuarkSheet`, which gives it a height cap and scrolling.
///
/// Key prefixes: `photo_filter_picker_favorites` on the favorites chip,
/// `photo_filter_picker_tag_<id>` on each tag's chip,
/// `photo_filter_picker_manage` on the manage button,
/// `photo_filter_picker_empty` on the no-tags line, and
/// `photo_filter_picker_error` on the error.
///
/// ```dart
/// PhotoFilterPicker(
///   favorites: filter.favorites,
///   tags: tags.tagItems,
///   selectedTagIds: {for (final id in filter.tagIds) '$id'},
///   isLoading: !tags.hasLoaded,
///   onFavoritesChanged: (on) => setFilter(filter.copyWith(favorites: on)),
///   onTagToggled: (tag, on) => toggleTag(tag.id, on),
///   onManageTags: openTagManager,
/// );
/// ```
class PhotoFilterPicker extends StatelessWidget {
  /// Creates the picker over [tags].
  const PhotoFilterPicker({
    required this.favorites,
    required this.tags,
    required this.selectedTagIds,
    required this.onFavoritesChanged,
    required this.onTagToggled,
    this.onManageTags,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// Whether only favorites are shown.
  final bool favorites;

  /// The viewer's tags, in the order they are offered.
  final List<PhotoTagItem> tags;

  /// The [PhotoTagItem.id]s of the tags chosen.
  final Set<String> selectedTagIds;

  /// Called with whether only favorites should show.
  final ValueChanged<bool> onFavoritesChanged;

  /// Called with a tag whose chip was tapped, and whether it is now chosen.
  final void Function(PhotoTagItem tag, bool selected) onTagToggled;

  /// Opens the place to rename and remove tags. Null leaves the button out.
  final VoidCallback? onManageTags;

  /// Whether the tags are loading. Shows a loader while there are none.
  final bool isLoading;

  /// A user-facing message for a load of the tags that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final error = this.error;
    final own = [
      for (final tag in tags)
        if (tag.isOwn) tag,
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: FilterChip(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('photo_filter_picker_favorites'),
            avatar: const Icon(QuarkIcons.star, size: 16),
            label: const Text('Favorites'),
            selected: favorites,
            onSelected: onFavoritesChanged,
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        Text('Tags', style: theme.textTheme.titleSmall),
        SizedBox(height: tokens.spacingSm),
        if (error != null)
          Text(
            error,
            key: const ValueKey('photo_filter_picker_error'),
            style: TextStyle(color: tokens.error),
          )
        else if (isLoading && own.isEmpty)
          const Center(child: QuarkLoader(size: 20))
        else if (own.isEmpty)
          Text(
            'No tags yet. Select photos and choose Tag to add one.',
            key: const ValueKey('photo_filter_picker_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          )
        else
          Wrap(
            spacing: tokens.spacingXs,
            runSpacing: tokens.spacingXs,
            children: [
              for (final tag in own)
                FilterChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('photo_filter_picker_tag_${tag.id}'),
                  avatar: const Icon(QuarkIcons.photo_tag, size: 16),
                  label: Text(tag.name, overflow: TextOverflow.ellipsis),
                  selected: selectedTagIds.contains(tag.id),
                  onSelected: (selected) => onTagToggled(tag, selected),
                ),
            ],
          ),
        if (onManageTags case final onManageTags?) ...[
          SizedBox(height: tokens.spacingMd),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('photo_filter_picker_manage'),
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
