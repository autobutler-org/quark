import 'package:material_ui/material_ui.dart';

import '../../models/book_locator_range.dart';
import 'book_selection_controller.dart';

/// Provides a [BookSelectionController] and an optional active search match
/// [highlightedRange] to descendant `BookSelectableSlice`s.
class BookSelectionScope extends InheritedWidget {
  /// Exposes [controller] and [highlightedRange] to [child] and its
  /// descendants.
  const BookSelectionScope({
    required this.controller,
    required super.child,
    this.highlightedRange,
    super.key,
  });

  /// The active book selection controller.
  final BookSelectionController controller;

  /// The currently highlighted search match, or null when none is active.
  final BookLocatorRange? highlightedRange;

  /// Returns the nearest [BookSelectionController], or null outside a book.
  static BookSelectionController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BookSelectionScope>()
      ?.controller;

  /// Returns the nearest active search match [BookLocatorRange], or null.
  static BookLocatorRange? maybeHighlightOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BookSelectionScope>()
      ?.highlightedRange;

  @override
  bool updateShouldNotify(BookSelectionScope oldWidget) =>
      oldWidget.controller != controller ||
      oldWidget.highlightedRange != highlightedRange;
}
