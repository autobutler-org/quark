import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The search input field at the top of `QuarkBookSearchResults`.
///
/// Key prefixes: `book_search_field` on the text field and `book_search_clear`
/// on its clear button.
class BookSearchField extends StatelessWidget {
  /// Creates a search input backed by [controller] and [focusNode].
  const BookSearchField({
    required this.controller,
    required this.focusNode,
    required this.hasText,
    required this.onChanged,
    required this.onClear,
    this.onSubmitted,
    this.autofocus = false,
    super.key,
  });

  /// Controller holding the current search query.
  final TextEditingController controller;

  /// Focus node attached to the search field.
  final FocusNode focusNode;

  /// Whether the field currently has text, which shows the clear button.
  final bool hasText;

  /// Called when the user edits the field.
  final ValueChanged<String> onChanged;

  /// Called when the clear button is tapped.
  final VoidCallback onClear;

  /// Called when the user submits the query from the keyboard.
  final ValueChanged<String>? onSubmitted;

  /// Whether the field requests focus when mounted.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingMd,
        tokens.spacingSm,
      ),
      child: TextField(
        key: const ValueKey('book_search_field'),
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        textInputAction: TextInputAction.search,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        decoration: InputDecoration(
          hintText: 'Search in book',
          prefixIcon: Icon(
            QuarkIcons.search,
            color: tokens.secondaryForeground,
          ),
          suffixIcon: hasText
              ? IconButton(
                  key: const ValueKey('book_search_clear'),
                  tooltip: 'Clear search',
                  icon: const Icon(QuarkIcons.close),
                  color: tokens.secondaryForeground,
                  onPressed: onClear,
                )
              : null,
          isDense: true,
        ),
      ),
    );
  }
}
