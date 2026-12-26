import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'settings_row.dart';

/// The Settings card that says whether people may open their files as a
/// network drive from a computer or phone, with the switch an admin turns it
/// on and off with (#5442).
///
/// The value is the caller's: [enabled] in, [onChanged] out. A null
/// [onChanged] shows the state in words and no switch, which is what a
/// member sees. [isLoading] shows a loader until the state is known,
/// [isWorking] locks the switch while a change is saved, and [error] is the
/// caller's sentence, with [onRetry] for a Try again button.
///
/// Key prefixes: `network_drive_switch_card`, `network_drive_switch` on the
/// admin's switch row, `network_drive_state` on a member's row, and
/// `network_drive_switch_retry`.
///
/// ```dart
/// NetworkDriveSwitchCard(
///   enabled: drive.enabled,
///   onChanged: isAdmin ? drive.setEnabled : null,
/// )
/// ```
class NetworkDriveSwitchCard extends StatelessWidget {
  /// Creates the card showing [enabled].
  const NetworkDriveSwitchCard({
    required this.enabled,
    this.onChanged,
    this.onRetry,
    this.isLoading = false,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Whether the network drive is turned on for this Quark.
  final bool enabled;

  /// Called with the new value when an admin flips the switch. Null shows
  /// the state without a switch.
  final ValueChanged<bool>? onChanged;

  /// Called when the user taps Try again under [error]; null hides it.
  final VoidCallback? onRetry;

  /// Whether the state is still loading, which shows a loader in its place.
  final bool isLoading;

  /// Whether a change is being saved, which locks the switch.
  final bool isWorking;

  /// User-facing error sentence from the app's error helper, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final onChanged = this.onChanged;

    return Card(
      key: const ValueKey('network_drive_switch_card'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  QuarkIcons.lan_outlined,
                  color: tokens.secondaryForeground,
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Network drive', style: theme.textTheme.titleMedium),
                      SizedBox(height: tokens.spacingXs),
                      Text(
                        'Open your Quark files from a computer or phone like '
                        'a USB drive, with the same folders and Trash.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacingMd,
                0,
                tokens.spacingMd,
                tokens.spacingSm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(QuarkIcons.error_outline, color: tokens.error),
                      SizedBox(width: tokens.spacingSm),
                      Expanded(
                        child: Text(
                          error!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: tokens.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (onRetry != null) ...[
                    SizedBox(height: tokens.spacingSm),
                    OutlinedButton(
                      key: const ValueKey('network_drive_switch_retry'),
                      onPressed: isLoading ? null : onRetry,
                      child: const Text('Try again'),
                    ),
                  ],
                ],
              ),
            ),
          const Divider(height: 1),
          if (isLoading)
            Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: const Center(child: QuarkLoader(size: 20)),
            )
          else if (onChanged != null)
            SettingsRow.toggle(
              key: const ValueKey('network_drive_switch'),
              title: const Text('Let people connect a network drive'),
              subtitle: Text(
                enabled
                    ? 'On. Turning it off disconnects every device until you '
                          'turn it back on; their passwords are kept.'
                    : 'Off. Turn it on so each person can add a password for '
                          'their computer or phone.',
              ),
              value: enabled,
              onChanged: isWorking ? null : onChanged,
            )
          else
            SettingsRow(
              key: const ValueKey('network_drive_state'),
              title: Text(enabled ? 'Turned on' : 'Turned off'),
              subtitle: Text(
                enabled
                    ? 'An admin of this Quark has turned the network drive on.'
                    : 'An admin of this Quark can turn the network drive on '
                          'in Settings.',
              ),
            ),
        ],
      ),
    );
  }
}
