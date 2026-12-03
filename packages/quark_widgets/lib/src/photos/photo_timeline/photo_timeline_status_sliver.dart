import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';

/// What a zoomed-out photo timeline shows instead of its months: a spinner
/// while the first load runs, the error, or the caller's empty state. Null
/// from [PhotoTimelineStatusSliver.of] when there are months to draw.
///
/// Shared by `PhotoYearsView` and `PhotoMonthsView`, in the same order of
/// precedence as `PhotoGrid`, so all three zoom levels agree on what an empty
/// or failed library looks like.
class PhotoTimelineStatusSliver extends StatelessWidget {
  /// Creates the sliver showing [child], centered, in the remaining space.
  const PhotoTimelineStatusSliver({required this.child, super.key});

  /// The spinner, error or empty state.
  final Widget child;

  /// The status to show for a timeline with [isEmpty] months, or null when
  /// its months should be drawn.
  static Widget? of({
    required bool isEmpty,
    required bool isLoading,
    required String? error,
    required Widget emptyState,
  }) {
    if (isLoading && isEmpty) {
      return const PhotoTimelineStatusSliver(
        child: Center(child: QuarkLoader()),
      );
    }
    if (error != null) {
      return PhotoTimelineStatusSliver(
        child: Center(child: Text(error, textAlign: TextAlign.center)),
      );
    }
    if (isEmpty) return PhotoTimelineStatusSliver(child: emptyState);
    return null;
  }

  @override
  Widget build(BuildContext context) =>
      SliverFillRemaining(hasScrollBody: false, child: child);
}
