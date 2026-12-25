import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../core/quark_tint_badge.dart';
import '../models/bluetooth_speaker_item.dart';
import '../theme/quark_tokens.dart';

/// The display's paired Bluetooth speaker (#5466): its name, a
/// **Connected** or **Off** badge, its battery when it reports one, and
/// **Test sound** and **Forget** buttons.
///
/// Data in, callbacks out: the caller plays the chime and forgets the
/// speaker, and composes any error sentence.
///
/// Key prefixes: `bluetooth_speaker_card_<id>`, `bluetooth_speaker_status`,
/// `bluetooth_speaker_battery`, `bluetooth_speaker_test_sound`,
/// `bluetooth_speaker_forget`, `bluetooth_speaker_busy` and
/// `bluetooth_speaker_error`.
///
/// ```dart
/// BluetoothSpeakerCard(
///   speaker: const BluetoothSpeakerItem(
///     id: 'AA:BB:CC:DD:EE:FF',
///     name: 'Kitchen Speaker',
///     connected: true,
///     battery: 80,
///   ),
///   onTestSound: controller.testSound,
///   onForget: controller.forget,
/// );
/// ```
class BluetoothSpeakerCard extends StatelessWidget {
  /// Creates a card for the paired [speaker].
  const BluetoothSpeakerCard({
    required this.speaker,
    this.isBusy = false,
    this.error,
    this.onTestSound,
    this.onForget,
    super.key,
  });

  /// The paired speaker.
  final BluetoothSpeakerItem speaker;

  /// Whether an action on the speaker is running. Disables the buttons.
  final bool isBusy;

  /// Caller-composed error sentence for a failed action, or null.
  final String? error;

  /// Plays the test chime on the speaker. Null disables the button.
  final VoidCallback? onTestSound;

  /// Forgets the speaker. Null disables the button.
  final VoidCallback? onForget;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final battery = speaker.battery;
    final status = speaker.connected ? 'Connected' : 'Off';
    return Card(
      key: ValueKey('bluetooth_speaker_card_${speaker.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(QuarkIcons.speaker, color: tokens.cardForeground),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(
                    speaker.name,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: tokens.cardForeground,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: tokens.spacingSm),
                QuarkTintBadge(
                  key: const ValueKey('bluetooth_speaker_status'),
                  label: status,
                  color: speaker.connected
                      ? tokens.success
                      : tokens.secondaryForeground,
                  semanticLabel: 'Speaker $status',
                ),
              ],
            ),
            if (battery != null) ...[
              SizedBox(height: tokens.spacingXs),
              Text(
                '$battery% battery',
                key: const ValueKey('bluetooth_speaker_battery'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
            ],
            SizedBox(height: tokens.spacingMd),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const ValueKey('bluetooth_speaker_test_sound'),
                  onPressed: isBusy || !speaker.connected ? null : onTestSound,
                  icon: const Icon(QuarkIcons.volume_up),
                  label: const Text('Test sound'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('bluetooth_speaker_forget'),
                  onPressed: isBusy ? null : onForget,
                  icon: const Icon(QuarkIcons.delete_outline),
                  label: const Text('Forget'),
                ),
                if (isBusy)
                  const QuarkLoader(
                    key: ValueKey('bluetooth_speaker_busy'),
                    size: 20,
                  ),
              ],
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error!,
                key: const ValueKey('bluetooth_speaker_error'),
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
