import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The strip under the Calendar bar that takes a search query over event
/// titles, places and notes (#4825).
///
/// Requests focus after its first frame so typing starts immediately even when
/// `CalendarPage`'s shortcut `Focus` already holds focus.
///
/// Keys: `calendar_search_field` on the text field and `calendar_search_close`
/// on the button that closes search.
class CalendarSearchBar extends StatefulWidget {
  /// Creates the search strip bound to [controller].
  const CalendarSearchBar({
    required this.controller,
    required this.onChanged,
    required this.onClose,
    super.key,
  });

  /// The text controller synchronized with the URL query parameter.
  final TextEditingController controller;

  /// Called with the text on every edit.
  final ValueChanged<String> onChanged;

  /// Called when the search strip is closed.
  final VoidCallback onClose;

  @override
  State<CalendarSearchBar> createState() => _CalendarSearchBarState();
}

class _CalendarSearchBarState extends State<CalendarSearchBar> {
  final _focusNode = FocusNode(debugLabel: 'calendar_search_field');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: tokens.chrome,
        border: Border(bottom: BorderSide(color: tokens.chromeBorder)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingLg,
        vertical: tokens.spacingSm,
      ),
      child: QuarkSearchField(
        key: const ValueKey('calendar_search_field'),
        controller: widget.controller,
        focusNode: _focusNode,
        autofocus: true,
        hintText: 'Search events, places and notes…',
        onChanged: widget.onChanged,
        onDismiss: widget.onClose,
        dismissTooltip: 'Close search',
        dismissKey: const ValueKey('calendar_search_close'),
      ),
    );
  }
}
