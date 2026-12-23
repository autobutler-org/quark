import 'package:material_ui/material_ui.dart';

import '../../core/quark_search_field.dart';

/// The search field at the top of a [SettingsHubList], keeping a
/// [TextEditingController] synchronized with the caller's [query].
///
/// Key prefixes:
/// - `settings_hub_search` on the text field
/// - `settings_hub_search_clear` on the clear button when [query] is non-empty
class SettingsHubSearchField extends StatefulWidget {
  /// Creates the search field displaying [query].
  const SettingsHubSearchField({
    required this.query,
    required this.onChanged,
    required this.hintText,
    super.key,
  });

  /// The current search text owned by the caller.
  final String query;

  /// Called whenever the user edits or clears the search text.
  final ValueChanged<String> onChanged;

  /// Placeholder shown while [query] is empty.
  final String hintText;

  @override
  State<SettingsHubSearchField> createState() => _SettingsHubSearchFieldState();
}

class _SettingsHubSearchFieldState extends State<SettingsHubSearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.query,
  );

  @override
  void didUpdateWidget(covariant SettingsHubSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return QuarkSearchField(
      key: const ValueKey('settings_hub_search'),
      controller: _controller,
      hintText: widget.hintText,
      onChanged: widget.onChanged,
      dismissKey: const ValueKey('settings_hub_search_clear'),
      onDismiss: widget.query.isEmpty ? null : () => widget.onChanged(''),
    );
  }
}
