import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';

/// Asks, in plain words, whether this phone should alert for new chat
/// messages while the app is open (#2427), then lets the phone ask its own
/// question.
///
/// It asks only when [alerts] says so: on a phone that does not allow the
/// app's alerts yet and was never asked about chat's. The chat page asks when
/// it opens. **Not now** is remembered, and Settings still offers to allow
/// them; closing the question without an answer asks again next time.
///
/// Keys: `chat_alerts_ask_confirm` and `chat_alerts_ask_cancel`.
Future<void> askForChatAlerts(
  BuildContext context,
  ChatAlertsController alerts,
) async {
  if (!alerts.shouldAsk) return;
  final allow = await confirmAction(
    context,
    title: 'Get chat alerts on this device?',
    message:
        'Quark can show an alert on this device when a message arrives in '
        'another channel. Alerts arrive only while the app is open: a closed '
        "app gets none. Your device will ask if that's OK.",
    confirmLabel: 'Allow alerts',
    cancelLabel: 'Not now',
    keyPrefix: 'chat_alerts_ask',
  );
  if (allow == null) return;
  if (allow) {
    await alerts.requestPermission();
  } else {
    await alerts.declinePermission();
  }
}
