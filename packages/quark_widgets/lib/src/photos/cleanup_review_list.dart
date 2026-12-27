import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/cleanup_burst_set.dart';
import '../models/large_media_item.dart';
import '../theme/quark_tokens.dart';
import 'cleanup_review_list/cleanup_burst_card.dart';
import 'cleanup_review_list/cleanup_section_heading.dart';
import 'large_media_list/large_media_delete_bar.dart';
import 'large_media_list/large_media_row.dart';

/// The cleanup review (#3500): one queue of bursts, screenshots and very
/// large videos, for freeing space in one sitting.
///
/// Holds nothing, and decides nothing: nothing starts marked, which items
/// are marked comes in as [selectedIds], and every tap goes out through
/// [onToggle]. A burst is one card whose frames are each marked Keep or
/// Delete, and it always keeps at least one: its last kept frame cannot be
/// tapped. A screenshot or video is a row; tapping it opens it through
/// [onOpen], and its circle marks it. A section with nothing in it is left
/// out, and one with more than it shows says so, from its total.
///
/// While anything is marked a bar at the bottom says how many and how big
/// ([selectedBytes]), and its button calls [onDeleteSelected]. How much was
/// freed is the caller's to say once the delete is done, never here.
///
/// Key prefixes: `cleanup_section_bursts`, `cleanup_section_screenshots` and
/// `cleanup_section_videos` on the headings; `cleanup_burst_<id>` on each
/// burst and `duplicate_photo_<id>` on each of its frames;
/// `large_media_<id>` and `large_media_select_<id>` on each screenshot and
/// video; `cleanup_review_empty` on the empty state, `cleanup_review_error`
/// on the error; and `large_media_selection_summary`,
/// `large_media_clear_selection` and `large_media_delete` on the delete bar.
///
/// ```dart
/// CleanupReviewList(
///   bursts: controller.bursts,
///   screenshots: controller.screenshots,
///   largeVideos: controller.largeVideos,
///   selectedIds: controller.selectedIds,
///   selectedBytes: controller.selectedBytes,
///   thumbnailBuilder: (context, id) => Image.network(urlFor(id)),
///   onOpen: open,
///   onToggle: controller.toggle,
///   onDeleteSelected: confirmAndDelete,
///   onClearSelection: controller.clearSelection,
/// );
/// ```
class CleanupReviewList extends StatelessWidget {
  /// Creates the review over its three sections.
  const CleanupReviewList({
    required this.bursts,
    required this.screenshots,
    required this.largeVideos,
    required this.selectedIds,
    required this.thumbnailBuilder,
    required this.onOpen,
    required this.onToggle,
    required this.onDeleteSelected,
    this.burstTotal,
    this.screenshotTotal,
    this.largeVideoTotal,
    this.selectedBytes = 0,
    this.onClearSelection,
    this.isLoading = false,
    this.isDeleting = false,
    this.error,
    super.key,
  });

  /// The bursts, newest first.
  final List<CleanupBurstSet> bursts;

  /// The screenshots, newest first.
  final List<LargeMediaItem> screenshots;

  /// The very large videos, largest first.
  final List<LargeMediaItem> largeVideos;

  /// How many bursts there are, shown or not. Null is [bursts]' length.
  final int? burstTotal;

  /// How many screenshots there are, shown or not. Null is [screenshots]'
  /// length.
  final int? screenshotTotal;

  /// How many very large videos there are, shown or not. Null is
  /// [largeVideos]' length.
  final int? largeVideoTotal;

  /// The ids of the frames, screenshots and videos marked for deletion.
  final Set<String> selectedIds;

  /// The marked items' sizes added up, for the delete bar.
  final int selectedBytes;

  /// Builds the thumbnail of the frame, screenshot or video with this id.
  /// The caller supplies the image.
  final Widget Function(BuildContext context, String id) thumbnailBuilder;

  /// Called with the id of a screenshot or video row that was tapped.
  final ValueChanged<String> onOpen;

  /// Called with the id of a frame tapped, or of a row whose circle was.
  final ValueChanged<String> onToggle;

  /// Called when the delete button is tapped.
  final VoidCallback onDeleteSelected;

  /// Called when the delete bar's Clear is tapped. Null hides Clear.
  final VoidCallback? onClearSelection;

  /// Whether the review is loading. Shows a loader while it is empty.
  final bool isLoading;

  /// Whether a delete is running, which busies the delete button.
  final bool isDeleting;

  /// A user-facing message for a load that failed, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final empty = bursts.isEmpty && screenshots.isEmpty && largeVideos.isEmpty;

    if (isLoading && empty) {
      return const Center(child: QuarkLoader());
    }
    if (error != null || empty) {
      // Scrolls even when it fits, so a caller's pull to refresh works on it.
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: error != null
                ? Center(
                    child: Padding(
                      padding: EdgeInsets.all(tokens.spacingLg),
                      child: Text(
                        error,
                        key: const ValueKey('cleanup_review_error'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : const EmptyStateWidget(
                    key: ValueKey('cleanup_review_empty'),
                    icon: QuarkIcons.photo_library,
                    headline: 'Nothing to clean up',
                    subtext:
                        'Bursts, screenshots and very large videos show up '
                        'here once Photos has looked through your library.',
                  ),
          ),
        ],
      );
    }

    Widget row(LargeMediaItem item) => LargeMediaRow(
      item: item,
      selected: selectedIds.contains(item.id),
      thumbnail: thumbnailBuilder(context, item.id),
      onOpen: () => onOpen(item.id),
      onToggle: () => onToggle(item.id),
    );
    // Built lazily: a long review only builds, and loads thumbnails for,
    // what is on screen.
    final entries = <Widget Function()>[
      if (bursts.isNotEmpty) ...[
        () => CleanupSectionHeading(
          name: 'bursts',
          title: 'Bursts',
          shown: bursts.length,
          total: burstTotal ?? bursts.length,
          note: 'Photos taken a moment apart that look alike.',
        ),
        for (final burst in bursts)
          () => Padding(
            padding: EdgeInsets.only(bottom: tokens.spacingSm),
            child: CleanupBurstCard(
              burst: burst,
              selectedIds: selectedIds,
              thumbnailBuilder: (context, frame) =>
                  thumbnailBuilder(context, frame.id),
              onToggle: onToggle,
            ),
          ),
      ],
      if (screenshots.isNotEmpty) ...[
        () => CleanupSectionHeading(
          name: 'screenshots',
          title: 'Screenshots',
          shown: screenshots.length,
          total: screenshotTotal ?? screenshots.length,
        ),
        for (final item in screenshots) () => row(item),
      ],
      if (largeVideos.isNotEmpty) ...[
        () => CleanupSectionHeading(
          name: 'videos',
          title: 'Very large videos',
          shown: largeVideos.length,
          total: largeVideoTotal ?? largeVideos.length,
          note: 'Largest first.',
        ),
        for (final item in largeVideos) () => row(item),
      ],
    ];

    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.all(tokens.spacingMd),
            itemCount: entries.length,
            itemBuilder: (context, index) => entries[index](),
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
