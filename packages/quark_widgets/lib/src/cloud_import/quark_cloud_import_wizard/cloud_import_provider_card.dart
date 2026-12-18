import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_tappable.dart';
import '../../models/cloud_import_provider.dart';
import '../../theme/quark_tokens.dart';

/// Selectable card representing one cloud provider in step 1 of
/// `QuarkCloudImportWizard` (#904).
class CloudImportProviderCard extends StatelessWidget {
  /// Creates a selectable card for [provider].
  const CloudImportProviderCard({
    required this.provider,
    required this.selected,
    required this.onSelect,
    super.key,
  });

  /// The provider metadata to render.
  final CloudImportProvider provider;

  /// Whether this provider is currently chosen.
  final bool selected;

  /// Called when the user selects this provider.
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusLg);

    return Semantics(
      button: true,
      selected: selected,
      label: '${provider.title}. ${provider.subtitle}',
      child: QuarkTappable(
        key: ValueKey('cloud_import_provider_${provider.id.name}'),
        onTap: onSelect,
        borderRadius: radius,
        child: Container(
          constraints: const BoxConstraints(minHeight: 72),
          padding: EdgeInsets.all(tokens.spacingMd),
          decoration: BoxDecoration(
            color: selected
                ? tokens.primary.withValues(alpha: 0.10)
                : tokens.card,
            borderRadius: radius,
            border: Border.all(
              color: selected ? tokens.primary : tokens.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected ? tokens.primary : tokens.sidebar,
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Icon(
                  provider.icon,
                  size: 22,
                  color: selected
                      ? tokens.primaryForeground
                      : tokens.secondaryForeground,
                ),
              ),
              SizedBox(width: tokens.spacingMd),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      provider.title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      provider.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: tokens.spacingSm),
              Icon(
                selected
                    ? QuarkIcons.check_circle_outline
                    : QuarkIcons.chevron_right,
                size: 20,
                color: selected ? tokens.primary : tokens.mutedForeground,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
