import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/feature_status_item.dart';
import '../../theme/quark_tokens.dart';

/// Collapsible list of working features rendered beneath any problem items.
class FeatureWorkingExpander extends StatelessWidget {
  /// Creates a collapsible expander for [features].
  const FeatureWorkingExpander({
    required this.features,
    required this.expanded,
    this.onToggle,
    super.key,
  });

  /// Working features to list when [expanded] is true.
  final List<FeatureCapabilityItem> features;

  /// Whether the list of working features is currently expanded.
  final bool expanded;

  /// Called when the user toggles the expander header.
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return Container(
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('features_working_toggle'),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            onTap: onToggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingMd,
                  vertical: tokens.spacingSm,
                ),
                child: Row(
                  children: [
                    Icon(
                      QuarkIcons.check_circle_outline,
                      size: 18,
                      color: tokens.success,
                    ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Text(
                        '${features.length} working',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: tokens.cardForeground,
                        ),
                      ),
                    ),
                    Icon(
                      expanded
                          ? QuarkIcons.expand_less
                          : QuarkIcons.expand_more,
                      size: 20,
                      color: tokens.secondaryForeground,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: tokens.border),
            Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < features.length; i++) ...[
                    if (i > 0) SizedBox(height: tokens.spacingSm),
                    Row(
                      key: ValueKey('feature_working_${features[i].id}'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            QuarkIcons.check_circle_outline,
                            size: 16,
                            color: tokens.success,
                          ),
                        ),
                        SizedBox(width: tokens.spacingSm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                features[i].name,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: tokens.cardForeground,
                                ),
                              ),
                              if (features[i].description.isNotEmpty)
                                Text(
                                  features[i].description,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: tokens.secondaryForeground,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
