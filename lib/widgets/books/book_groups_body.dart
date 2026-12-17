import 'package:material_ui/material_ui.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/widgets/slides/slides_error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books page's Authors or Series tab (#4893): the load state, the error
/// or disconnected view, an empty state, or the authors as
/// [QuarkBookAuthorRow]s or the series as [QuarkBookSeriesCard]s, as [kind]
/// says.
///
/// Every state scrolls, so a phone, whose bar has no refresh button, can
/// pull it to refresh (#4150).
///
/// Key prefixes: [QuarkBookAuthorRow]'s `book_author_<id>` and
/// [QuarkBookSeriesCard]'s `book_series_<id>`, and [SlidesErrorView]'s
/// `slides_retry`.
class BookGroupsBody extends StatelessWidget {
  /// Shows [groups], or the state standing in for them.
  const BookGroupsBody({
    required this.kind,
    required this.loading,
    required this.error,
    required this.groups,
    required this.onRetry,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// Whether [groups] are authors or series.
  final BookGroupKind kind;

  /// Whether the first lists are still on their way, with nothing to show.
  final bool loading;

  /// The thrown object from the last refresh, not its message.
  final Object? error;

  /// The authors or the series, in order.
  final List<BookGroupItem> groups;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Called with the author or series tapped.
  final ValueChanged<BookGroupItem> onOpen;

  /// Builds a cover for an author or a series; null draws placeholders.
  final Widget Function(BuildContext context, BookGroupItem group)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: QuarkLoader());
    final error = this.error;
    final isAuthors = kind == BookGroupKind.author;
    if (error != null && groups.isEmpty) {
      return SlidesErrorView(
        error: error,
        action: isAuthors ? 'load the authors' : 'load the series',
        onRetry: onRetry,
      );
    }
    if (groups.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyStateWidget(
              icon: isAuthors
                  ? QuarkIcons.person_outline
                  : QuarkIcons.menu_book_outlined,
              headline: isAuthors ? 'No authors yet' : 'No series yet',
              subtext: isAuthors
                  ? 'The people who wrote your books show here once you add '
                        'PDF and EPUB files to Files.'
                  : 'When your books belong to a series, such as a set of '
                        'novels, the series shows here.',
            ),
          ),
        ],
      );
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: groups.length,
      itemBuilder: (context, i) => isAuthors
          ? QuarkBookAuthorRow(
              author: groups[i],
              onOpen: onOpen,
              coverBuilder: coverBuilder,
            )
          : QuarkBookSeriesCard(
              series: groups[i],
              onOpen: onOpen,
              coverBuilder: coverBuilder,
            ),
    );
  }
}
