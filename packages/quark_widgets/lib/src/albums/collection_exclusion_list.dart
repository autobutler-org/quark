import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/collection_exclusion_item.dart';
import '../theme/quark_tokens.dart';

/// The photos taken out of a rule-based collection by hand, each with a "Put
/// back" button: the rules would keep them, so putting one back makes it a
/// member again.
///
/// Holds nothing: the photos, whether they are loading, and an error sentence
/// the caller composed come in, and [onRestore] goes out with a photo's id.
/// It lays itself out as a column, so give it to a scroll view.
///
/// Key prefixes: `collection_exclusion_<id>` on each row and
/// `collection_exclusion_restore_<id>` on its button.
///
/// ```dart
/// CollectionExclusionList(
///   photos: controller.exclusions,
///   isLoading: controller.exclusionsLoading,
///   onRestore: controller.restoreExclusion,
/// );
/// ```
class CollectionExclusionList extends StatelessWidget {
  /// Creates the list over [photos].
  const CollectionExclusionList({
    required this.photos,
    required this.onRestore,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The photos taken out, most recent first.
  final List<CollectionExclusionItem> photos;

  /// Called with a photo's id when its "Put back" button is tapped.
  final ValueChanged<String> onRestore;

  /// Whether the photos are still loading.
  final bool isLoading;

  /// The caller's sentence about a failed load, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final hint = TextStyle(color: tokens.mutedForeground);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Taken out by hand',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        SizedBox(height: tokens.spacingSm),
        if (isLoading)
          const Center(child: QuarkLoader(size: 20))
        else if (error != null)
          Text(error, style: TextStyle(color: tokens.error))
        else if (photos.isEmpty)
          Text('No photos have been taken out.', style: hint)
        else
          for (final photo in photos)
            ListTile(
              key: ValueKey('collection_exclusion_${photo.id}'),
              contentPadding: EdgeInsets.zero,
              title: Text(photo.name, overflow: TextOverflow.ellipsis),
              subtitle: photo.folder.isEmpty
                  ? null
                  : Text(photo.folder, overflow: TextOverflow.ellipsis),
              trailing: TextButton(
                key: ValueKey('collection_exclusion_restore_${photo.id}'),
                onPressed: () => onRestore(photo.id),
                child: const Text('Put back'),
              ),
            ),
      ],
    );
  }
}
