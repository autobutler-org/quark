import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';

/// Asks, in plain words, whether this phone should alert for new chat
/// messages (#2427), then lets the phone ask its own question.
///
/// It says what a closed app gets, which differs by device: a push wakes an
/// iPhone (#5526), while Android checks about every 15 minutes (#5524) unless
/// Instant chat alerts are on (#5525), and a push wakes only
/// the App Store's Mac app (#5901).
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
  final whenClosed = switch (defaultTargetPlatform) {
    TargetPlatform.iOS => ', even when the app is closed.',
    TargetPlatform.android =>
      '. While the app is closed, alerts can be 15 minutes late or more. To '
          'get them right away, turn on Instant chat alerts in Settings.',
    _ =>
      '. While the app is closed, only Quark from the App Store can alert you.',
  };
  final allow = await confirmAction(
    context,
    title: 'Get chat alerts on this device?',
    message:
        'Quark can show an alert on this device when a message arrives in '
        "another channel$whenClosed Your device will ask if that's OK.",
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
