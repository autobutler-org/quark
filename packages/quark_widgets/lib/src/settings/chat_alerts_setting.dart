import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import '../theme/quark_tokens.dart';
import 'settings_row.dart';

/// The Settings section for **Chat alerts** (#2427, #5469): the account's
/// **Do Not Disturb** switch on every platform, plus on mobile
/// ([showPhoneAlerts]) the note saying phone alerts arrive only while Quark is
/// open and optional phone-permission status rows.
///
/// The value is the caller's, [doNotDisturb] in and [onDoNotDisturbChanged]
/// out. A null [onDoNotDisturbChanged] disables the switch. With [onAllow]
/// set, the phone has not let the app show alerts yet, and a row offers to
/// ask it. With [blocked], the phone said no, and a line says how to allow
/// them.
///
/// Keys: `settings_chat_alerts_note` on the explanation,
/// `settings_chat_alerts_allow` on the row that asks the phone,
/// `settings_chat_alerts_blocked` on the line about the phone's settings,
/// `settings_chat_do_not_disturb` on the switch row, and
/// `settings_chat_alerts_error` on the error line.
///
/// ```dart
/// ChatAlertsSetting(
///   doNotDisturb: alerts.doNotDisturb,
///   showPhoneAlerts: alerts.isSupported,
///   blocked: alerts.isBlocked,
///   onDoNotDisturbChanged: alerts.setDoNotDisturb,
/// )
/// ```
class ChatAlertsSetting extends StatelessWidget {
  /// Creates the section showing [doNotDisturb].
  const ChatAlertsSetting({
    required this.doNotDisturb,
    this.onDoNotDisturbChanged,
    this.showPhoneAlerts = true,
    this.onAllow,
    this.blocked = false,
    this.error,
    super.key,
  });

  /// What the section says chat alerts are.
  static const note =
      'This phone shows an alert for a new message only while Quark is open. '
      'When the app is closed, you get no chat alerts. An alert names the '
      'channel and never shows the message.';

  /// Whether every chat alert is stopped.
  final bool doNotDisturb;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onDoNotDisturbChanged;

  /// Whether this device supports phone alerts (iOS and Android). When false
  /// (web and desktop), phone-only notes and permission prompts stay hidden
  /// while the account-wide Do Not Disturb switch remains available.
  final bool showPhoneAlerts;

  /// Asks the phone to let the app show alerts; null leaves the row out, as
  /// when they are already allowed.
  final VoidCallback? onAllow;

  /// Whether the phone refused to let the app show alerts, so none can show
  /// until they are allowed in the phone's own settings.
  final bool blocked;

  /// Why the last load or save failed, worded for the user; null shows
  /// nothing.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    return QuarkSection(
      title: 'Chat alerts',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showPhoneAlerts) ...[
            Text(
              note,
              key: const ValueKey('settings_chat_alerts_note'),
              style: TextStyle(color: tokens.mutedForeground),
            ),
            if (blocked)
              Padding(
                padding: EdgeInsets.only(top: tokens.spacingSm),
                child: const Text(
                  "Your phone isn't letting Quark show alerts. To get them, "
                  "allow notifications for Quark in your phone's settings.",
                  key: ValueKey('settings_chat_alerts_blocked'),
                ),
              )
            else if (onAllow != null)
              SettingsRow(
                key: const ValueKey('settings_chat_alerts_allow'),
                title: const Text('Allow alerts on this phone'),
                subtitle: const Text("Your phone will ask if that's OK."),
                onTap: onAllow,
              ),
          ],
          SettingsRow.toggle(
            key: const ValueKey('settings_chat_do_not_disturb'),
            title: const Text('Do Not Disturb'),
            subtitle: const Text(
              'No chat alerts from any channel, on any of your phones. To '
              "quiet one channel, choose Mute alerts in that channel's "
              'settings.',
            ),
            value: doNotDisturb,
            onChanged: onDoNotDisturbChanged,
          ),
          if (error != null)
            Text(
              error,
              key: const ValueKey('settings_chat_alerts_error'),
              style: TextStyle(color: tokens.error),
            ),
        ],
      ),
    );
  }
}
