import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/large_media_item.dart';
import '../theme/quark_tokens.dart';
import 'large_media_list/large_media_delete_bar.dart';
import 'large_media_list/large_media_row.dart';

/// The biggest photos and videos, largest first, for the Photos storage view
/// (#4189).
///
/// Holds nothing: the items come in a page at a time, which are marked comes
/// in as [selectedIds], and every tap goes out. Tapping a row opens the item
/// through [onOpen]; its circle marks it through [onToggle]. While anything
/// is marked a bar at the bottom says how many and how big, and its button
/// calls [onDeleteSelected]. With [onLoadMore], a button after the last item
/// asks for the next page.
///
/// [header] scrolls with the list, above the items, so a summary can sit
/// there without taking a fixed share of a phone's screen.
///
/// Key prefixes: `large_media_<id>` and `large_media_select_<id>` on each
/// item, `large_media_load_more` on the more button, `large_media_empty` on
/// the empty state, `large_media_error` on the error, and
/// `large_media_selection_summary`, `large_media_clear_selection` and
/// `large_media_delete` on the delete bar.
///
/// ```dart
/// LargeMediaList(
///   header: PhotoStorageSummary(drives: drives),
///   items: controller.items,
///   selectedIds: controller.selectedIds,
///   thumbnailBuilder: (context, item) => Image.network(urlFor(item)),
///   onOpen: open,
///   onToggle: controller.toggle,
///   onDeleteSelected: confirmAndDelete,
///   onLoadMore: controller.hasMore ? controller.loadMore : null,
/// );
/// ```
class LargeMediaList extends StatelessWidget {
  /// Creates the list over [items].
  const LargeMediaList({
    required this.items,
    required this.selectedIds,
    required this.thumbnailBuilder,
    required this.onOpen,
    required this.onToggle,
    required this.onDeleteSelected,
    this.header,
    this.onLoadMore,
    this.onClearSelection,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.isDeleting = false,
    this.error,
    super.key,
  });

  /// The items loaded so far, largest first.
  final List<LargeMediaItem> items;

  /// The [LargeMediaItem.id]s marked for deletion.
  final Set<String> selectedIds;

  /// Builds an item's thumbnail. The caller supplies the image.
  final Widget Function(BuildContext context, LargeMediaItem item)
  thumbnailBuilder;

  /// Called with the id of a row that was tapped.
  final ValueChanged<String> onOpen;

  /// Called with the id of an item whose circle was tapped.
  final ValueChanged<String> onToggle;

  /// Called when the delete button is tapped.
  final VoidCallback onDeleteSelected;

  /// Shown above the items, scrolling with them.
  final Widget? header;

  /// Asks for the next page. Null hides the more button, for when every
  /// item is loaded.
  final VoidCallback? onLoadMore;

  /// Called when the delete bar's Clear is tapped. Null hides Clear.
  final VoidCallback? onClearSelection;

  /// Whether the first page is loading. Shows a loader while there are no
  /// items.
  final bool isLoading;

  /// Whether a later page is loading, which busies the more button.
  final bool isLoadingMore;

  /// Whether a delete is running, which busies the delete button.
  final bool isDeleting;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final header = this.header;
    final error = this.error;
    final onLoadMore = this.onLoadMore;

    final selectedBytes = items
        .where((item) => selectedIds.contains(item.id))
        .fold<int>(0, (sum, item) => sum + item.sizeBytes);
    return Column(
      children: [
        Expanded(
          child: ListView(
            // Scrolls even when it fits, for a pull to refresh.
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.all(tokens.spacingMd),
            children: [
              ?header,
              if (header != null) SizedBox(height: tokens.spacingLg),
              Text(
                'Biggest items',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.mutedForeground,
                ),
              ),
              SizedBox(height: tokens.spacingSm),
              if (error != null)
                Text(
                  error,
                  key: const ValueKey('large_media_error'),
                  textAlign: TextAlign.center,
                )
              else if (isLoading && items.isEmpty)
                const Center(child: QuarkLoader())
              else if (items.isEmpty)
                Text(
                  'No photos or videos yet.',
                  key: const ValueKey('large_media_empty'),
                  style: TextStyle(color: tokens.mutedForeground),
                )
              else
                for (final item in items)
                  LargeMediaRow(
                    item: item,
                    selected: selectedIds.contains(item.id),
                    thumbnail: thumbnailBuilder(context, item),
                    onOpen: () => onOpen(item.id),
                    onToggle: () => onToggle(item.id),
                  ),
              if (error == null && onLoadMore != null && items.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: tokens.spacingSm),
                  child: Center(
                    child: OutlinedButton(
                      key: const ValueKey('large_media_load_more'),
                      onPressed: isLoadingMore ? null : onLoadMore,
                      child: isLoadingMore
                          ? const QuarkLoader(size: 20)
                          : const Text('Show more'),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (selectedIds.isNotEmpty)
          LargeMediaDeleteBar(
            count: selectedIds.length,
            bytes: selectedBytes,
            onDelete: onDeleteSelected,
            onClear: onClearSelection,
            isDeleting: isDeleting,
          ),
      ],
    );
  }
}
