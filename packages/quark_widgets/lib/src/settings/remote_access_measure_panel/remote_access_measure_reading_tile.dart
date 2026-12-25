import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/remote_access_diagnostic.dart';
import '../../models/remote_access_measure_reading.dart';
import '../../theme/quark_tokens.dart';

/// One reading of [RemoteAccessMeasurePanel]: an icon for its tone, the
/// network and when it was checked, how the device reached the Quark, and a
/// sentence per detail.
///
/// Key: `remote_access_measure_reading_<id>`.
class RemoteAccessMeasureReadingTile extends StatelessWidget {
  /// Creates the tile for [reading].
  const RemoteAccessMeasureReadingTile({required this.reading, super.key});

  /// The reading to show.
  final RemoteAccessMeasureReading reading;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final (icon, color) = switch (reading.tone) {
      RemoteAccessDiagnosticTone.good => (
        QuarkIcons.check_circle_outline,
        tokens.success,
      ),
      RemoteAccessDiagnosticTone.warning => (
        QuarkIcons.warning_amber,
        tokens.warning,
      ),
      RemoteAccessDiagnosticTone.problem => (
        QuarkIcons.error_outline,
        tokens.error,
      ),
      RemoteAccessDiagnosticTone.neutral => (
        QuarkIcons.info_outline,
        tokens.mutedForeground,
      ),
    };
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    return Padding(
      key: ValueKey('remote_access_measure_reading_${reading.id}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: tokens.spacingSm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      reading.network,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(reading.measured, style: muted),
                  ],
                ),
                Text(reading.headline, style: theme.textTheme.bodyMedium),
                for (final detail in reading.details)
                  Text(
                    detail,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tokens.secondaryForeground,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
