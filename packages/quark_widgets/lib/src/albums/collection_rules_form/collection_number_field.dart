import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// A text field holding one whole number or nothing, for
/// `CollectionRulesForm`'s size bounds: digits only, and an empty field is
/// null. Every edit comes back through [onChanged].
///
/// It owns its text, so the cursor stays where the user put it; a [value]
/// the caller replaced with a different number replaces the text.
///
/// Key prefixes: none of its own; the form keys it.
class CollectionNumberField extends StatefulWidget {
  /// Creates the field over [value].
  const CollectionNumberField({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// The field's label.
  final String label;

  /// The number as it stands, or null for none.
  final int? value;

  /// Called with the number after every edit, null once the field is empty.
  final ValueChanged<int?> onChanged;

  @override
  State<CollectionNumberField> createState() => _CollectionNumberFieldState();
}

class _CollectionNumberFieldState extends State<CollectionNumberField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.value?.toString() ?? '',
  );

  @override
  void didUpdateWidget(CollectionNumberField old) {
    super.didUpdateWidget(old);
    // Only a number the caller replaced moves the text; the echo of what was
    // just typed leaves the cursor alone.
    if (int.tryParse(_text.text) != widget.value) {
      _text.text = widget.value?.toString() ?? '';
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
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(6),
      ],
      decoration: InputDecoration(labelText: widget.label),
      onChanged: (text) => widget.onChanged(int.tryParse(text)),
    );
  }
}
