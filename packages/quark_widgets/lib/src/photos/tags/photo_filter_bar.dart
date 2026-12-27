import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/photo_filter_item.dart';
import '../../theme/quark_tokens.dart';

/// The filters narrowing the photos on show, as a row of chips that wraps on
/// a narrow screen.
///
/// Each chip's close button calls [onClear] with that filter's id. With two
/// or more filters a "Clear all" chip follows and calls [onClearAll]. With no
/// filters the bar takes no space.
///
/// Key prefixes: `photo_filter_<id>` on each chip,
/// `photo_filter_clear_<id>` on its close button, and
/// `photo_filter_clear_all` on the clear-all chip.
///
/// ```dart
/// PhotoFilterBar(
///   filters: [
///     if (controller.favoritesOnly)
///       const PhotoFilterItem(
///         id: 'favorites',
///         label: 'Favorites',
///         icon: QuarkIcons.star,
///       ),
///     for (final tag in controller.tagFilters)
///       PhotoFilterItem(
///         id: 'tag:${tag.id}',
///         label: tag.name,
///         icon: QuarkIcons.photo_tag,
///       ),
///   ],
///   onClear: controller.clearFilter,
///   onClearAll: controller.clearFilters,
/// );
/// ```
class PhotoFilterBar extends StatelessWidget {
  /// Creates the bar over [filters].
  const PhotoFilterBar({
    required this.filters,
    required this.onClear,
    required this.onClearAll,
    super.key,
  });

  /// The active filters, in the order they are shown.
  final List<PhotoFilterItem> filters;

  /// Called with the [PhotoFilterItem.id] of the chip whose close button was
  /// tapped.
  final ValueChanged<String> onClear;

  /// Called when "Clear all" is tapped.
  final VoidCallback onClearAll;

  @override
  Widget build(BuildContext context) {
    if (filters.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);

    return Wrap(
      spacing: tokens.spacingXs,
      runSpacing: tokens.spacingXs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final filter in filters)
          InputChip(
            key: ValueKey('photo_filter_${filter.id}'),
            avatar: Icon(filter.icon, size: 16),
            label: Text(filter.label, overflow: TextOverflow.ellipsis),
            deleteIcon: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Icon(
                QuarkIcons.close,
                key: ValueKey('photo_filter_clear_${filter.id}'),
                size: 16,
              ),
            ),
            deleteButtonTooltipMessage: 'Clear filter',
            onDeleted: () => onClear(filter.id),
          ),
        if (filters.length > 1)
          ActionChip(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('photo_filter_clear_all'),
            avatar: const Icon(QuarkIcons.clear_filters, size: 16),
            label: const Text('Clear all'),
            onPressed: onClearAll,
          ),
      ],
    );
  }
}
