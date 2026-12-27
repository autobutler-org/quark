import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/remote_access_measure_network.dart';
import '../models/remote_access_measure_reading.dart';
import '../theme/quark_tokens.dart';
import 'remote_access_measure_panel/remote_access_measure_reading_tile.dart';

/// A connection check, network by network (#4469): the person says which
/// kind of network the device is on, runs the check, and reads how it
/// reached the Quark there, how quickly the Quark answered and how fast it
/// sent, with the last reading kept for each network.
///
/// The panel only shows what it is given. The caller runs the check, words
/// the readings, remembers them, and builds and copies the report.
///
/// Key prefixes: `remote_access_measure` on the panel,
/// `remote_access_measure_network_<id>` on each network choice,
/// `remote_access_measure_run` and `remote_access_measure_copy` on the
/// buttons (the copy button is rendered only when its callback is supplied),
/// `remote_access_measure_progress` on the line saying what a running check
/// is doing, `remote_access_measure_empty` on the line shown before the
/// first reading, `remote_access_measure_reading_<id>` on each reading, and
/// `remote_access_measure_error` on the error line.
///
/// ```dart
/// RemoteAccessMeasurePanel(
///   networks: const [
///     RemoteAccessMeasureNetwork(id: 'home', label: 'Home Wi-Fi'),
///     RemoteAccessMeasureNetwork(id: 'mobile', label: 'Mobile data'),
///   ],
///   selectedNetworkId: controller.networkId,
///   onNetworkSelected: controller.selectNetwork,
///   readings: controller.readings,
///   isMeasuring: controller.isMeasuring,
///   error: controller.error,
///   onMeasure: controller.measure,
/// );
/// ```
class RemoteAccessMeasurePanel extends StatelessWidget {
  /// Creates the panel over [networks] and [readings].
  const RemoteAccessMeasurePanel({
    required this.networks,
    required this.selectedNetworkId,
    required this.onNetworkSelected,
    required this.readings,
    required this.onMeasure,
    this.isMeasuring = false,
    this.progress,
    this.error,
    this.onCopyReport,
    this.copyUnavailableReason,
    super.key,
  });

  /// The kinds of network to choose between, in order.
  final List<RemoteAccessMeasureNetwork> networks;

  /// The id of the network the next check is filed under.
  final String selectedNetworkId;

  /// Called with a network's id when the person chooses it.
  final ValueChanged<String> onNetworkSelected;

  /// The last reading for each network checked so far, in order.
  final List<RemoteAccessMeasureReading> readings;

  /// Runs a check on the chosen network.
  final VoidCallback onMeasure;

  /// Whether a check is running, which disables the choices and the run
  /// button and shows a loader on it.
  final bool isMeasuring;

  /// What the running check is doing, such as "Timing a download…", shown
  /// only while [isMeasuring].
  final String? progress;

  /// Why the last check failed, already in words for the user, or null.
  final String? error;

  /// Copies the report. Null hides the button.
  final VoidCallback? onCopyReport;

  /// Why copying is impossible right now, which disables the copy button and
  /// becomes its tooltip.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.secondaryForeground,
    );
    final error = this.error;
    final progress = this.progress;
    final copyReason = copyUnavailableReason;
    return Column(
      key: const ValueKey('remote_access_measure'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Which network is this device on right now?', style: muted),
        SizedBox(height: tokens.spacingXs),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            for (final network in networks)
              ChoiceChip(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('remote_access_measure_network_${network.id}'),
                label: Text(network.label),
                selected: network.id == selectedNetworkId,
                onSelected: isMeasuring
                    ? null
                    : (_) => onNetworkSelected(network.id),
              ),
          ],
        ),
        SizedBox(height: tokens.spacingSm),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            FilledButton.tonalIcon(
              key: const ValueKey('remote_access_measure_run'),
              onPressed: isMeasuring ? null : onMeasure,
              icon: isMeasuring
                  ? const QuarkLoader(size: 16)
                  : const Icon(QuarkIcons.refresh, size: 18),
              label: Text(isMeasuring ? 'Checking…' : 'Check this connection'),
            ),
            if (onCopyReport case final onCopy?)
              Tooltip(
                message: copyReason ?? 'Copy the results to send to support',
                child: OutlinedButton.icon(
                  key: const ValueKey('remote_access_measure_copy'),
                  onPressed: copyReason == null && readings.isNotEmpty
                      ? onCopy
                      : null,
                  icon: const Icon(QuarkIcons.content_copy, size: 18),
                  label: const Text('Copy results'),
                ),
              ),
          ],
        ),
        if (isMeasuring && progress != null) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            progress,
            key: const ValueKey('remote_access_measure_progress'),
            style: muted,
          ),
        ],
        if (error != null) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            error,
            key: const ValueKey('remote_access_measure_error'),
            style: TextStyle(color: tokens.error),
          ),
        ],
        SizedBox(height: tokens.spacingSm),
        if (readings.isEmpty)
          Text(
            'No checks yet. A check takes up to half a minute and uses about '
            '10 MB of data.',
            key: const ValueKey('remote_access_measure_empty'),
            style: muted,
          ),
        for (final reading in readings)
          RemoteAccessMeasureReadingTile(reading: reading),
      ],
    );
  }
}
