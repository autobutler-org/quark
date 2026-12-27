import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/photo_dates.dart';

/// A dropdown of time zones written as offsets ("UTC+1"), the way a camera
/// records them, rather than 400 place names (#4174).
///
/// Key: whatever [key] the caller gives, on the dropdown itself.
class PhotoOffsetDropdown extends StatelessWidget {
  /// Creates the dropdown showing [value].
  const PhotoOffsetDropdown({
    required this.value,
    required this.onChanged,
    this.label = 'Time zone',
    super.key,
  });

  /// The offset chosen, minutes east of UTC.
  final int value;

  /// Called with the offset picked.
  final ValueChanged<int> onChanged;

  /// The field's label.
  final String label;

  @override
  Widget build(BuildContext context) {
    final offsets = PhotoDates.offsets.contains(value)
        ? PhotoDates.offsets
        : ([...PhotoDates.offsets, value]..sort());
    return DropdownButtonFormField<int>(
      mouseCursor: WidgetStateMouseCursor.clickable,
      dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      isExpanded: true,
      items: [
        for (final offset in offsets)
          DropdownMenuItem(
            value: offset,
            child: Text(PhotoDates.offsetLabel(offset)),
          ),
      ],
      onChanged: (offset) {
        if (offset != null) onChanged(offset);
      },
    );
  }
}
