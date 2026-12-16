import 'package:material_ui/material_ui.dart';

import 'calendar_event_editor/event_color_picker.dart';

/// Asks which color a followed calendar's events are drawn in (#4885): the
/// event colors as swatches, [value] checked. Picking one calls [onSelected]
/// at once; there is no separate OK.
///
/// It does not close itself: the caller that pushed it pops it.
///
/// Key prefixes: `event_color_<index>` on each swatch and
/// `calendar_color_cancel`.
///
/// ```dart
/// showDialog<int>(
///   context: context,
///   builder: (ctx) => CalendarColorDialog(
///     name: 'School terms',
///     value: 2,
///     onSelected: (index) => Navigator.of(ctx).pop(index),
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class CalendarColorDialog extends StatelessWidget {
  /// Creates the question for the calendar called [name].
  const CalendarColorDialog({
    required this.name,
    required this.value,
    required this.onSelected,
    required this.onCancel,
    super.key,
  });

  /// The calendar's name, for the title.
  final String name;

  /// The index of its color now.
  final int value;

  /// Called with the index of the color picked.
  final ValueChanged<int> onSelected;

  /// Called when Cancel is pressed.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text('Color for $name'),
      content: EventColorPicker(value: value, onChanged: onSelected),
      actions: [
        TextButton(
          key: const ValueKey('calendar_color_cancel'),
          onPressed: onCancel,
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
