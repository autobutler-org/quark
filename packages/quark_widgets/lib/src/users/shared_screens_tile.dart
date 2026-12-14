import 'package:material_ui/material_ui.dart';

import '../settings/settings_row.dart';
import '../theme/quark_tokens.dart';

/// The switch that decides whether several people can use one photo frame,
/// each signing it in from their own phone (#3438).
///
/// It is off until an admin turns it on, and the subtitle says plainly what
/// each choice means for whose photos a frame can show. Whether it is on is
/// the caller's state, [enabled] in and [onChanged] out. While [isBusy] the
/// switch holds still, so a second tap cannot race the first.
///
/// Key prefixes: `shared_screens_toggle` on the switch row.
///
/// ```dart
/// SharedScreensTile(
///   enabled: controller.sharedScreensEnabled,
///   isBusy: controller.isSavingSharedScreens,
///   onChanged: controller.setSharedScreensEnabled,
/// );
/// ```
class SharedScreensTile extends StatelessWidget {
  /// Creates the switch showing [enabled].
  const SharedScreensTile({
    required this.enabled,
    this.isBusy = false,
    this.onChanged,
    super.key,
  });

  /// Whether several people can use one frame. Written out as On or Off
  /// ahead of the subtitle, so the state never rests on the switch's color
  /// alone.
  final bool enabled;

  /// Whether a change is being saved. Disables the switch, and the subtitle
  /// says so.
  final bool isBusy;

  /// Called with the new setting. Null disables the switch.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final detail = isBusy
        ? 'Saving...'
        : enabled
        ? 'Each person signs the frame in with their own phone, and it asks '
              "who's looking. Anyone in front of the frame can show any of "
              'their albums.'
        : "A frame shows one person's albums. When someone else signs it in, "
              'the first person is signed out of it.';

    return SettingsRow.toggle(
      key: const ValueKey('shared_screens_toggle'),
      flush: true,
      title: const Text('Let several people use one photo frame'),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: enabled ? 'On' : 'Off',
              style: TextStyle(
                color: tokens.foreground,
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(text: ' · $detail'),
          ],
        ),
        style: TextStyle(color: tokens.mutedForeground),
      ),
      value: enabled,
      onChanged: isBusy ? null : onChanged,
    );
  }
}
