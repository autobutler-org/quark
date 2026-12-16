import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings switch for calendar alerts on this phone (#4845): renders
/// `CalendarAlertsSetting` from [CalendarAlertsController] and saves each
/// flip through it. Turning alerts on asks the phone for permission when it
/// does not have it yet.
///
/// App-coupled: the controller talks to the phone. Shown on iOS and Android
/// while signed in.
///
/// ```dart
/// if (CalendarAlertsController.instance.isSupported)
///   const CalendarAlertsSettingSection()
/// ```
class CalendarAlertsSettingSection extends StatelessWidget {
  /// Creates the section. A test passes its own [controller].
  const CalendarAlertsSettingSection({this.controller, super.key});

  /// The alerts; the app's [CalendarAlertsController] when null.
  final CalendarAlertsController? controller;

  @override
  Widget build(BuildContext context) {
    final alerts = controller ?? CalendarAlertsController.instance;
    return ListenableBuilder(
      listenable: alerts,
      builder: (context, _) => CalendarAlertsSetting(
        enabled: alerts.enabled,
        blocked: alerts.isBlocked,
        onChanged: alerts.setEnabled,
      ),
    );
  }
}
