import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../models/book_highlight.dart';
import '../../models/book_locator_range.dart';
import 'book_selection_controller.dart';

/// Provides a [BookSelectionController], the book's saved [highlights], and an
/// optional active search match [highlightedRange] to descendant
/// `BookSelectableSlice`s.
class BookSelectionScope extends InheritedWidget {
  /// Exposes [controller], [highlights], and [highlightedRange] to [child] and
  /// its descendants.
  const BookSelectionScope({
    required this.controller,
    this.highlights = const [],
    required super.child,
    this.highlightedRange,
    super.key,
  });

  /// The active book selection controller.
  final BookSelectionController controller;

  /// The currently highlighted search match, or null when none is active.
  final BookLocatorRange? highlightedRange;

  /// Saved highlights drawn behind text in matching slices.
  final List<BookHighlight> highlights;

  /// Returns the nearest [BookSelectionScope], or null outside a book.
  static BookSelectionScope? maybeOfScope(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BookSelectionScope>();

  /// Returns the nearest [BookSelectionController], or null outside a book.
  static BookSelectionController? maybeOf(BuildContext context) =>
      maybeOfScope(context)?.controller;

  /// Returns the nearest active search match [BookLocatorRange], or null.
  static BookLocatorRange? maybeHighlightOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BookSelectionScope>()
      ?.highlightedRange;

  @override
  bool updateShouldNotify(BookSelectionScope oldWidget) =>
      oldWidget.controller != controller ||
      oldWidget.highlightedRange != highlightedRange ||
      !listEquals(oldWidget.highlights, highlights);
}
