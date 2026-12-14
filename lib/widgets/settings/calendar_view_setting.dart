import 'package:material_ui/material_ui.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/widgets/calendar/calendar_bar_bottom.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings control choosing the view Calendar opens on (#2521): a
/// heading over a dropdown of Automatic, then List, Day, Week, Month and
/// Upcoming in the order the calendar's own view switch lists them.
/// Automatic, a null [value], opens List on a phone and Week otherwise
/// (#4231).
///
/// The caller owns the value; this renders it and reports the pick.
///
/// Key: `settings_calendar_view` on the dropdown.
///
/// ```dart
/// CalendarViewSetting(
///   value: settings.defaultCalendarView.value,
///   onChanged: settings.setDefaultCalendarView,
/// )
/// ```
class CalendarViewSetting extends StatelessWidget {
  /// Creates the control showing [value].
  const CalendarViewSetting({
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// The view Calendar opens on now, or null for Automatic.
  final CalendarView? value;

  /// Called with the view the user picked, or null for Automatic.
  final ValueChanged<CalendarView?> onChanged;

  /// The dropdown's value for Automatic. The dropdown holds slugs, since a
  /// null value would read as nothing chosen.
  static const String automatic = 'automatic';

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: 'Calendar opens on',
      child: QuarkDropdownField<String>(
        key: const ValueKey('settings_calendar_view'),
        initialValue: value?.slug ?? automatic,
        items: [
          const DropdownMenuItem(
            value: automatic,
            child: Text('Automatic (List on a phone)'),
          ),
          for (final view in CalendarBarBottom.order)
            DropdownMenuItem(
              value: view.slug,
              child: Text(CalendarBarBottom.label(view)),
            ),
        ],
        onChanged: (slug) {
          if (slug == null) return;
          onChanged(
            CalendarView.values.where((v) => v.slug == slug).firstOrNull,
          );
        },
      ),
    );
  }
}
