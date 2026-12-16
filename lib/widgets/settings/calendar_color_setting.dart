import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_colors_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings › General › Calendar color (#4838): the package's
/// [CalendarPersonColors] fed from a [CalendarColorsController]. A person
/// picks their own color; an admin sees and changes everyone's.
///
/// App-coupled: the controller calls `CalendarService` and reads the
/// signed-in account from `AppSettings`. Shown while signed in, since the
/// color belongs to the account.
///
/// Keys: those of [CalendarPersonColors].
///
/// ```dart
/// if (signedIn) const CalendarColorSetting()
/// ```
class CalendarColorSetting extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const CalendarColorSetting({this.controller, super.key});

  /// The setting; a new [CalendarColorsController] when null.
  final CalendarColorsController? controller;

  @override
  State<CalendarColorSetting> createState() => _CalendarColorSettingState();
}

class _CalendarColorSettingState extends State<CalendarColorSetting> {
  late final CalendarColorsController _controller =
      widget.controller ?? CalendarColorsController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final c = _controller;
      final error = c.error;
      return CalendarPersonColors(
        isLoading: c.isLoading,
        error: error == null ? null : Errors.message(error, c.errorAction),
        people: [
          for (final person in c.people)
            CalendarPersonColorItem(
              username: person.username,
              colorIndex: person.colorIndex,
              isYou: person.username == c.me,
            ),
        ],
        onChanged: c.setColor,
      );
    },
  );
}
