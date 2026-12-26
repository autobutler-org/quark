import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/activity_item.dart';
import '../theme/quark_tokens.dart';
import 'activity_list/activity_row.dart';

/// What happened to an account, or to every account on the Quark, one
/// sentence per event in the order given, with a button for older ones.
///
/// Loading, the error and the empty list are the caller's to decide, and each
/// renders on its own. The rows lay out as a column, so the list sits in a
/// page's own scroll view with the sections around it. It shows what it is
/// given: the caller writes each sentence and fetches each page.
///
/// Key prefixes: `activity_row_<id>` on each row, and `activity_show_older`
/// on the button.
///
/// ```dart
/// ActivityList(
///   items: items,
///   hasMore: controller.hasMore,
///   onShowOlder: controller.loadMore,
/// );
/// ```
class ActivityList extends StatelessWidget {
  /// Creates the list of [items].
  const ActivityList({
    required this.items,
    this.isLoading = false,
    this.error,
    this.emptyHeadline = 'Nothing yet',
    this.hasMore = false,
    this.isLoadingMore = false,
    this.onShowOlder,
    super.key,
  });

  /// The events, in the order they are shown.
  final List<ActivityItem> items;

  /// Whether the events are still loading. Shows a spinner in place of the
  /// rows.
  final bool isLoading;

  /// A sentence saying why the events could not be loaded, composed by the
  /// caller. Shown in place of the rows.
  final String? error;

  /// What the list says when there are no events.
  final String emptyHeadline;

  /// Whether there are older events than [items]. Shows the Show older
  /// button under the rows.
  final bool hasMore;

  /// Whether older events are loading. Shows a spinner in place of the Show
  /// older button.
  final bool isLoadingMore;

  /// Called when the person asks for older events. Null disables the button.
  final VoidCallback? onShowOlder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;

    if (isLoading) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: const Center(child: QuarkLoader()),
      );
    }
    if (error != null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.spacingMd),
        child: Text(error, style: TextStyle(color: tokens.error)),
      );
    }
    if (items.isEmpty) {
      return EmptyStateWidget(
        icon: QuarkIcons.access_time_outlined,
        headline: emptyHeadline,
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, item) in items.indexed) ...[
          if (index > 0) const Divider(height: 1),
          ActivityRow(key: ValueKey('activity_row_${item.id}'), item: item),
        ],
        if (isLoadingMore)
          Padding(
            padding: EdgeInsets.all(tokens.spacingSm),
            child: const Center(child: QuarkLoader(size: 20)),
          )
        else if (hasMore)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Tooltip(
              message: 'Show earlier activity',
              child: TextButton(
                key: const ValueKey('activity_show_older'),
                onPressed: onShowOlder,
                child: const Text('Show older'),
              ),
            ),
          ),
      ],
    );
  }
}
