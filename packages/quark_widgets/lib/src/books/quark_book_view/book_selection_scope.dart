import 'package:material_ui/material_ui.dart';

import 'book_selection_controller.dart';

/// Provides a [BookSelectionController] to descendant `BookSelectableSlice`s.
class BookSelectionScope extends InheritedWidget {
  /// Exposes [controller] to [child] and its descendants.
  const BookSelectionScope({
    required this.controller,
    required super.child,
    super.key,
  });

  /// The active book selection controller.
  final BookSelectionController controller;

  /// Returns the nearest [BookSelectionController], or null outside a book.
  static BookSelectionController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BookSelectionScope>()
      ?.controller;

  @override
  bool updateShouldNotify(BookSelectionScope oldWidget) =>
      oldWidget.controller != controller;
}
