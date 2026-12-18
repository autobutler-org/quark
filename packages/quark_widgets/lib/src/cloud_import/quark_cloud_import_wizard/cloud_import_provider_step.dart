import 'package:material_ui/material_ui.dart';

import '../../models/cloud_import_provider.dart';
import '../../theme/quark_tokens.dart';
import 'cloud_import_provider_card.dart';

/// Step 1 of `QuarkCloudImportWizard`: responsive grid/list of selectable
/// cloud providers (#904).
class CloudImportProviderStep extends StatelessWidget {
  /// Creates step 1.
  const CloudImportProviderStep({
    required this.providers,
    required this.selectedProviderId,
    required this.onSelectProvider,
    required this.onNext,
    super.key,
  });

  /// Providers to offer.
  final List<CloudImportProvider> providers;

  /// Currently selected provider id, or null if none chosen yet.
  final CloudImportProviderId? selectedProviderId;

  /// Called when the user selects a provider card.
  final ValueChanged<CloudImportProviderId> onSelectProvider;

  /// Called when the user taps **Next: Export instructions**.
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Where are you moving from?',
          style: theme.textTheme.headlineSmall?.copyWith(
            color: tokens.foreground,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          'Choose a cloud provider to follow step-by-step export instructions '
          'and bring your archives into Quark.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
        SizedBox(height: tokens.spacingLg),
        LayoutBuilder(
          builder: (context, constraints) {
            final spacing = tokens.spacingMd;
            final twoColumns = constraints.maxWidth >= 580;
            final cardWidth = twoColumns
                ? (constraints.maxWidth - spacing) / 2
                : constraints.maxWidth;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: [
                for (final provider in providers)
                  SizedBox(
                    width: cardWidth,
                    child: CloudImportProviderCard(
                      provider: provider,
                      selected: provider.id == selectedProviderId,
                      onSelect: () => onSelectProvider(provider.id),
                    ),
                  ),
              ],
            );
          },
        ),
        SizedBox(height: tokens.spacingLg),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(
            key: const ValueKey('cloud_import_next_instructions'),
            onPressed: selectedProviderId == null ? null : onNext,
            child: const Text('Next: Export instructions'),
          ),
        ),
      ],
    );
  }
}
