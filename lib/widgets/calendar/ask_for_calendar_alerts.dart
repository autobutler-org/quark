import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';

/// Asks, in plain words, whether this phone should alert when a calendar
/// reminder is due (#4845), then lets the phone ask its own question.
///
/// It asks only when [alerts] says so: on a phone, with alerts on, and the
/// phone never asked before. The Calendar asks after the first save of an
/// event with a reminder, never at sign-in. **Not now** turns calendar
/// alerts off for this phone, and the event form then says how to turn them
/// on. Closing the question without an answer asks again next time.
///
/// Keys: `calendar_alerts_ask_confirm` and `calendar_alerts_ask_cancel`.
Future<void> askForCalendarAlerts(
  BuildContext context,
  CalendarAlertsController alerts,
) async {
  if (!alerts.shouldAsk) return;
  final allow = await confirmAction(
    context,
    title: 'Get alerts on this device?',
    message:
        'Quark can show an alert on this device when a calendar reminder is '
        "due, even when the app is closed. Your device will ask if that's OK.",
    confirmLabel: 'Allow alerts',
    cancelLabel: 'Not now',
    keyPrefix: 'calendar_alerts_ask',
  );
  if (allow == null) return;
  if (allow) {
    await alerts.requestPermission();
  } else {
    await alerts.setEnabled(false);
  }
}
