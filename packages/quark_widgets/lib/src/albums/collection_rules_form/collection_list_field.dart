import 'package:material_ui/material_ui.dart';

/// A text field holding a short list, typed with commas between the entries,
/// for `CollectionRulesForm`: "png, heic". Every edit comes back through
/// [onChanged] as the trimmed entries, blanks dropped.
///
/// It owns its text, so the cursor stays where the user put it; a [values]
/// the caller replaced with a different list replaces the text.
///
/// Key prefixes: none of its own; the form keys it.
class CollectionListField extends StatefulWidget {
  /// Creates the field over [values].
  const CollectionListField({
    required this.label,
    required this.values,
    required this.onChanged,
    this.helper,
    super.key,
  });

  /// The field's label.
  final String label;

  /// The entries as they stand.
  final List<String> values;

  /// Called with the entries after every edit.
  final ValueChanged<List<String>> onChanged;

  /// A line under the field saying what to type, or null.
  final String? helper;

  /// The entries [text] holds.
  static List<String> parse(String text) => [
    for (final part in text.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  @override
  State<CollectionListField> createState() => _CollectionListFieldState();
}

class _CollectionListFieldState extends State<CollectionListField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.values.join(', '),
  );

  @override
  void didUpdateWidget(CollectionListField old) {
    super.didUpdateWidget(old);
    // Only a list the caller replaced moves the text; the echo of what was
    // just typed parses to the same entries and leaves the cursor alone.
    final typed = CollectionListField.parse(_text.text);
    if (typed.join(',') != widget.values.join(',')) {
      _text.text = widget.values.join(', ');
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _text,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
        helperMaxLines: 2,
      ),
      onChanged: (text) => widget.onChanged(CollectionListField.parse(text)),
    );
  }
}
