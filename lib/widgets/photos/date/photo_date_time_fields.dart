import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/photos/date/photo_offset_dropdown.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A date button, a time button and a time zone dropdown, for saying when a
/// photo was taken (#4174). [wallClock] is the clock where the photo was
/// taken: only its fields are shown and changed.
///
/// Keys: `photo_date_field_date`, `photo_date_field_time` and
/// `photo_date_field_zone`.
class PhotoDateTimeFields extends StatelessWidget {
  /// Creates the fields showing [wallClock] in [offsetMinutes].
  const PhotoDateTimeFields({
    required this.wallClock,
    required this.offsetMinutes,
    required this.onWallClockChanged,
    required this.onOffsetChanged,
    super.key,
  });

  /// The date and time chosen, as the clock read where the photo was taken.
  final DateTime wallClock;

  /// The time zone chosen, minutes east of UTC.
  final int offsetMinutes;

  /// Called with the new date and time.
  final ValueChanged<DateTime> onWallClockChanged;

  /// Called with the new time zone.
  final ValueChanged<int> onOffsetChanged;

  Future<void> _pickDate(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: wallClock,
      firstDate: DateTime(1800),
      lastDate: DateTime(DateTime.now().year + 1, 12, 31),
    );
    if (picked == null) return;
    onWallClockChanged(
      DateTime(
        picked.year,
        picked.month,
        picked.day,
        wallClock.hour,
        wallClock.minute,
        wallClock.second,
      ),
    );
  }

  Future<void> _pickTime(BuildContext context) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(wallClock),
    );
    if (picked == null) return;
    onWallClockChanged(
      DateTime(
        wallClock.year,
        wallClock.month,
        wallClock.day,
        picked.hour,
        picked.minute,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('photo_date_field_date'),
          onPressed: () => _pickDate(context),
          icon: const Icon(QuarkIcons.calendar_today_outlined, size: 18),
          label: Text(
            '${CalendarLabels.dayTitle(wallClock)}, ${wallClock.year}',
          ),
        ),
        SizedBox(height: tokens.spacingSm),
        OutlinedButton.icon(
          key: const ValueKey('photo_date_field_time'),
          onPressed: () => _pickTime(context),
          icon: const Icon(QuarkIcons.access_time_outlined, size: 18),
          label: Text(CalendarLabels.time(wallClock)),
        ),
        SizedBox(height: tokens.spacingMd),
        PhotoOffsetDropdown(
          key: const ValueKey('photo_date_field_zone'),
          value: offsetMinutes,
          onChanged: onOffsetChanged,
        ),
      ],
    );
  }
}
