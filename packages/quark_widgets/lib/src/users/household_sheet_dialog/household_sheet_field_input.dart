import 'package:material_ui/material_ui.dart';

/// One optional text input inside [HouseholdSheetDialog] (#5224).
class HouseholdSheetFieldInput extends StatelessWidget {
  /// Creates an optional household sheet text field.
  const HouseholdSheetFieldInput({
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.hint,
    this.enabled = true,
    this.textInputAction = TextInputAction.next,
    this.onSubmitted,
    super.key,
  });

  /// Deterministic key placed directly on the [TextField].
  final Key fieldKey;

  /// Controller holding the transient text for this field.
  final TextEditingController controller;

  /// Plain-language label above the field.
  final String label;

  /// Example hint text explaining what to type (or leave blank).
  final String hint;

  /// Whether the field accepts typing.
  final bool enabled;

  /// Keyboard action button for this field.
  final TextInputAction textInputAction;

  /// Called when the user submits from the last field.
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: fieldKey,
      controller: controller,
      enabled: enabled,
      textInputAction: textInputAction,
      onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintMaxLines: 2,
        border: const OutlineInputBorder(),
      ),
    );
  }
}
