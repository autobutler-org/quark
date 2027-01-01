import 'package:material_ui/material_ui.dart';
import 'package:quark/models/book_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books bar's switch between the grid of covers and the list.
///
/// A wide bar shows both choices as a [QuarkBarSegmentedToggle], as Files
/// does. Below [QuarkBarChip.compactBreakpoint], where the bar has no room
/// for the words, it shows one button that switches to the other view, its
/// glyph and tooltip naming where it goes.
///
/// Key prefixes: `bar_segment_grid` and `bar_segment_list` on the wide
/// toggle, and `books_view_toggle` on the phone's button.
class BooksViewToggle extends StatelessWidget {
  /// Shows [view] as the one on.
  const BooksViewToggle({required this.view, required this.onView, super.key});

  /// The view showing now.
  final BookView view;

  /// Called with the view chosen.
  final ValueChanged<BookView> onView;

  @override
  Widget build(BuildContext context) {
    if (QuarkBarChip.isCompact(context)) {
      final grid = view == BookView.grid;
      return QuarkBarIconButton(
        key: const ValueKey('books_view_toggle'),
        icon: grid ? QuarkIcons.view_list_rounded : QuarkIcons.grid_view,
        tooltip: grid ? 'Show as a list' : 'Show as covers',
        onPressed: () => onView(grid ? BookView.list : BookView.grid),
      );
    }
    return QuarkBarSegmentedToggle(
      segments: const [
        QuarkBarSegment(id: 'grid', icon: QuarkIcons.grid_view, label: 'Grid'),
        QuarkBarSegment(
          id: 'list',
          icon: QuarkIcons.view_list_rounded,
          label: 'List',
        ),
      ],
      selectedId: view.id,
      onSelected: (id) => onView(BookView.parse(id) ?? BookView.grid),
    );
  }
}
