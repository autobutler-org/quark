import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/bluetooth_speaker_item.dart';
import '../settings/settings_row.dart';
import '../theme/quark_tokens.dart';

/// Finding a Bluetooth speaker for the display (#5466): how to put the
/// speaker in pairing mode, a **Find speakers** button, a loader while the
/// 30-second scan runs, and the speakers found, each paired with one tap.
///
/// Data in, callbacks out: the caller runs the scan and the pairing and
/// composes any error sentence. The list shows names only; the caller tells
/// apart two speakers that share a name.
///
/// Key prefixes: `bluetooth_scan_find`, `bluetooth_scan_scanning`,
/// `bluetooth_scan_empty`, `bluetooth_scan_error`,
/// `bluetooth_scan_speaker_<id>` and `bluetooth_scan_pairing_<id>`.
///
/// ```dart
/// BluetoothSpeakerScanList(
///   speakers: controller.foundSpeakers,
///   isScanning: controller.isScanning,
///   hasScanned: controller.hasScanned,
///   onFindSpeakers: controller.findSpeakers,
///   onPair: controller.pair,
/// );
/// ```
class BluetoothSpeakerScanList extends StatelessWidget {
  /// Creates the scan list over [speakers].
  const BluetoothSpeakerScanList({
    required this.speakers,
    this.isScanning = false,
    this.hasScanned = false,
    this.pairingId,
    this.error,
    this.onFindSpeakers,
    this.onPair,
    super.key,
  });

  /// The speakers the scan found that are not paired yet.
  final List<BluetoothSpeakerItem> speakers;

  /// Whether a scan is running. Shows a loader and disables the button.
  final bool isScanning;

  /// Whether a scan has run, so an empty list says nothing was found.
  final bool hasScanned;

  /// The id of the speaker being paired, or null. While set, every row is
  /// disabled and that row shows a loader.
  final String? pairingId;

  /// Caller-composed error sentence for a failed scan or pairing, or null.
  final String? error;

  /// Starts a scan. Null disables the button.
  final VoidCallback? onFindSpeakers;

  /// Pairs the tapped speaker. Null disables the rows.
  final ValueChanged<BluetoothSpeakerItem>? onPair;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: tokens.secondaryForeground,
    );
    final busy = isScanning || pairingId != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Turn on your speaker and hold its Bluetooth button until its light '
          'flashes.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.cardForeground,
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              key: const ValueKey('bluetooth_scan_find'),
              onPressed: busy ? null : onFindSpeakers,
              icon: const Icon(QuarkIcons.search),
              label: const Text('Find speakers'),
            ),
            if (isScanning)
              Row(
                key: const ValueKey('bluetooth_scan_scanning'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  const QuarkLoader(size: 20),
                  SizedBox(width: tokens.spacingSm),
                  Text('Looking for speakers…', style: secondary),
                ],
              ),
          ],
        ),
        for (final speaker in speakers)
          SettingsRow(
            key: ValueKey('bluetooth_scan_speaker_${speaker.id}'),
            leading: speaker.id == pairingId
                ? QuarkLoader(
                    key: ValueKey('bluetooth_scan_pairing_${speaker.id}'),
                    size: 20,
                  )
                : const Icon(QuarkIcons.speaker),
            title: Text(speaker.name),
            subtitle: Text(
              speaker.id == pairingId ? 'Pairing…' : 'Tap to pair',
            ),
            onTap: pairingId != null || onPair == null
                ? null
                : () => onPair!(speaker),
          ),
        if (speakers.isEmpty && hasScanned && !isScanning) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            'No speakers found. Make sure the speaker is in pairing mode and '
            'try again.',
            key: const ValueKey('bluetooth_scan_empty'),
            style: secondary,
          ),
        ],
        if (error != null) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error!,
            key: const ValueKey('bluetooth_scan_error'),
            style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
          ),
        ],
      ],
    );
  }
}
