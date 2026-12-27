import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One field of `QuarkBookEditDialog`: a labeled text box, the names in the
/// library that match what is being typed, and what the book itself says
/// when that is different.
///
/// Key prefixes: `book_edit_<name>` on the text box,
/// `book_edit_<name>_own` on what the book says, and
/// `book_edit_<name>_suggestion_<index>` on each suggestion.
class BookEditField extends StatelessWidget {
  /// The field called [name] in keys, editing [controller].
  const BookEditField({
    required this.name,
    required this.label,
    required this.controller,
    required this.enabled,
    this.helper,
    this.error,
    this.own,
    this.maxLines = 1,
    this.keyboardType,
    this.suggestions = const [],
    this.onSuggestion,
    super.key,
  });

  /// The field's name in keys, such as `title`.
  final String name;

  /// The text box's label.
  final String label;

  /// Holds the text.
  final TextEditingController controller;

  /// Whether the text can be changed.
  final bool enabled;

  /// How to fill the field in; null for a field that needs no word.
  final String? helper;

  /// Why the text cannot be saved; null when it can.
  final String? error;

  /// What the book itself says, shown when it is not what the field holds;
  /// null leaves it out, and an empty text reads "nothing".
  final String? own;

  /// How many lines the box grows to.
  final int maxLines;

  /// The keyboard to bring up.
  final TextInputType? keyboardType;

  /// Names in the library that match what is being typed.
  final List<String> suggestions;

  /// Called with a suggestion when it is tapped.
  final ValueChanged<String>? onSuggestion;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final own = this.own;
    final pick = onSuggestion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: ValueKey('book_edit_$name'),
          controller: controller,
          enabled: enabled,
          minLines: 1,
          maxLines: maxLines,
          keyboardType: maxLines > 1 ? TextInputType.multiline : keyboardType,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            labelText: label,
            helperText: helper,
            errorText: error,
            helperMaxLines: 2,
            errorMaxLines: 2,
            border: const OutlineInputBorder(),
          ),
        ),
        if (suggestions.isNotEmpty && pick != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingXs),
            child: Wrap(
              spacing: tokens.spacingXs,
              runSpacing: tokens.spacingXs,
              children: [
                for (final (i, suggestion) in suggestions.indexed)
                  ActionChip(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    key: ValueKey('book_edit_${name}_suggestion_$i'),
                    label: Text(suggestion),
                    onPressed: enabled ? () => pick(suggestion) : null,
                  ),
              ],
            ),
          ),
        if (own != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingXs),
            child: Text(
              'The book says: ${own.isEmpty ? 'nothing' : own}',
              key: ValueKey('book_edit_${name}_own'),
              style: TextStyle(color: tokens.secondaryForeground),
            ),
          ),
      ],
    );
  }
}
