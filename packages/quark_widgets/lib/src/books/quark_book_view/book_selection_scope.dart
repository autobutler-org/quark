import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:material_ui/material_ui.dart';

import '../../models/book_highlight.dart';
import '../../models/book_locator_range.dart';
import '../../models/book_read_aloud_highlight.dart';
import 'book_selection_controller.dart';

/// Provides a [BookSelectionController], the book's saved [highlights], an
/// optional active search match [highlightedRange], and an optional repaint-only
/// [readAloudHighlight] to descendant `BookSelectableSlice`s.
class BookSelectionScope extends InheritedWidget {
  /// Exposes [controller], [highlights], [highlightedRange], and
  /// [readAloudHighlight] to [child] and its descendants.
  const BookSelectionScope({
    required this.controller,
    this.highlights = const [],
    required super.child,
    this.highlightedRange,
    this.readAloudHighlight,
    super.key,
  });

  /// The active book selection controller.
  final BookSelectionController controller;

  /// The currently highlighted search match, or null when none is active.
  final BookLocatorRange? highlightedRange;

  /// Saved highlights drawn behind text in matching slices.
  final List<BookHighlight> highlights;

  /// Repaint-only live Read Aloud sentence and word highlight (#4912).
  final ValueListenable<BookReadAloudHighlight?>? readAloudHighlight;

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

  /// Returns the nearest repaint-only Read Aloud highlight listenable, or null.
  static ValueListenable<BookReadAloudHighlight?>? maybeReadAloudHighlightOf(
    BuildContext context,
  ) => maybeOfScope(context)?.readAloudHighlight;

  @override
  bool updateShouldNotify(BookSelectionScope oldWidget) =>
      oldWidget.controller != controller ||
      oldWidget.highlightedRange != highlightedRange ||
      oldWidget.readAloudHighlight != readAloudHighlight ||
      !listEquals(oldWidget.highlights, highlights);
}
