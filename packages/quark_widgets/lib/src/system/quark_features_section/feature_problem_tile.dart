import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/feature_status_item.dart';
import '../../theme/quark_tokens.dart';

/// One degraded or unavailable feature row rendered inside
/// `QuarkFeaturesSection`.
class FeatureProblemTile extends StatelessWidget {
  /// Creates a problem tile for [feature].
  const FeatureProblemTile({required this.feature, super.key});

  /// The degraded or unavailable feature to display.
  final FeatureCapabilityItem feature;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final isDegraded = feature.status == FeatureHealthStatus.degraded;
    final accent = isDegraded ? tokens.warning : tokens.error;
    final icon = isDegraded
        ? QuarkIcons.warning_amber
        : QuarkIcons.error_outline;
    final statusLabel = isDegraded ? 'Limited' : 'Unavailable';
    final explanation = feature.impact.isNotEmpty
        ? feature.impact
        : feature.description;

    return Container(
      key: ValueKey('feature_problem_${feature.id}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 20, color: accent),
          ),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      feature.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.cardForeground,
                      ),
                    ),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(tokens.radiusSm),
                      ),
                      child: Text(
                        statusLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (explanation.isNotEmpty) ...[
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    explanation,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
