import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Chooses what narrows the Photos grid (#3567): a [PhotoFilterPicker] in a
/// bottom sheet, offering favorites and the account's tags from [tags], and
/// setting [photos]' filter as each chip is turned. The grid lists again
/// behind the sheet, in the sort already chosen, and in the album showing
/// when there is one.
///
/// "Manage tags" calls [onManageTags], which the page answers with the tag
/// list.
///
/// Key prefixes: none of its own; the picker's carry theirs.
///
/// ```dart
/// PhotoFilterSheet.show(
///   context,
///   photos: controller,
///   tags: tags,
///   onManageTags: openTagManager,
/// );
/// ```
class PhotoFilterSheet extends StatelessWidget {
  /// Creates the sheet's body over [photos] and [tags].
  const PhotoFilterSheet({
    required this.photos,
    required this.tags,
    this.onManageTags,
    super.key,
  });

  /// Shows the picker in a sheet titled "Filter photos", loading the
  /// account's tags when they have not been yet.
  static Future<void> show(
    BuildContext context, {
    required PhotosController photos,
    required PhotoTagsController tags,
    VoidCallback? onManageTags,
  }) {
    if (!tags.hasLoaded) tags.load();
    return showQuarkSheet<void>(
      context,
      title: 'Filter photos',
      builder: (_) => PhotoFilterSheet(
        photos: photos,
        tags: tags,
        onManageTags: onManageTags,
      ),
    );
  }

  /// The grid the filter narrows.
  final PhotosController photos;

  /// The account's tags, to offer.
  final PhotoTagsController tags;

  /// Opens the tag list. Null leaves the button out.
  final VoidCallback? onManageTags;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([photos, tags]),
    builder: (context, _) {
      final filter = photos.filter;
      final error = tags.error;
      return PhotoFilterPicker(
        favorites: filter.favorites,
        tags: tags.tagItems,
        selectedTagIds: {for (final id in filter.tagIds) '$id'},
        isLoading: !tags.hasLoaded,
        error: error == null || tags.hasLoaded
            ? null
            : Errors.photoTag(error, 'load your tags'),
        onFavoritesChanged: (on) =>
            photos.setFilter(filter.copyWith(favorites: on)),
        onTagToggled: (tag, on) {
          final id = int.parse(tag.id);
          photos.setFilter(on ? filter.withTag(id) : filter.withoutTag(id));
        },
        onManageTags: onManageTags,
      );
    },
  );
}
