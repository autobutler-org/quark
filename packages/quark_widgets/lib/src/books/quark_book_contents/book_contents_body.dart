import 'package:material_ui/material_ui.dart';

import '../../core/quark_segmented_choice.dart';
import '../../models/book_contents_entry.dart';
import '../../theme/quark_tokens.dart';
import 'book_contents_list.dart';

/// The inside of `QuarkBookContents` when a companion [pages] view (such as
/// PDF page thumbnails and Go to page) is also available (#4905).
///
/// When [entries] is empty, [pages] shows straight away without a switcher or
/// empty-contents notice. When [entries] is non-empty, opens on the Contents
/// outline with a two-way toggle to switch to [pages].
class BookContentsBody extends StatefulWidget {
  /// Creates the body for [entries] and optional [pages].
  const BookContentsBody({
    required this.entries,
    required this.currentChapter,
    required this.onSelect,
    this.pages,
    this.outlineLabel = 'Contents',
    this.pagesLabel = 'Pages',
    super.key,
  });

  /// The book's table of contents.
  final List<BookContentsEntry> entries;

  /// The chapter (or 0-based page) the reader is in.
  final int currentChapter;

  /// Called with the tapped outline entry.
  final ValueChanged<BookContentsEntry> onSelect;

  /// Optional companion pages view (thumbnails + Go to page).
  final Widget? pages;

  /// Label for the outline segment when both views are available.
  final String outlineLabel;

  /// Label for the pages segment when both views are available.
  final String pagesLabel;

  @override
  State<BookContentsBody> createState() => _BookContentsBodyState();
}

class _BookContentsBodyState extends State<BookContentsBody> {
  bool _showPages = false;

  @override
  void didUpdateWidget(BookContentsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entries.isEmpty && widget.pages != null) {
      _showPages = true;
    } else if (oldWidget.entries.isEmpty && widget.entries.isNotEmpty) {
      _showPages = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.pages;
    if (pages == null) {
      return BookContentsList(
        entries: widget.entries,
        currentChapter: widget.currentChapter,
        onSelect: widget.onSelect,
      );
    }
    if (widget.entries.isEmpty) return pages;

    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacingMd,
            tokens.spacingSm,
            tokens.spacingMd,
            tokens.spacingXs,
          ),
          child: QuarkSegmentedChoice<bool>(
            segments: [
              ButtonSegment(
                value: false,
                label: Text(
                  widget.outlineLabel,
                  key: const ValueKey('book_contents_tab_outline'),
                ),
              ),
              ButtonSegment(
                value: true,
                label: Text(
                  widget.pagesLabel,
                  key: const ValueKey('book_contents_tab_pages'),
                ),
              ),
            ],
            selected: _showPages,
            onChanged: (showPages) => setState(() => _showPages = showPages),
          ),
        ),
        Flexible(
          child: _showPages
              ? pages
              : BookContentsList(
                  entries: widget.entries,
                  currentChapter: widget.currentChapter,
                  onSelect: widget.onSelect,
                ),
        ),
      ],
    );
  }
}
