import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/cloud_import_provider.dart';
import '../../theme/quark_tokens.dart';

/// Step 2 of `QuarkCloudImportWizard`: numbered provider-specific export
/// instructions, external link button, and multi-zip tip (#904).
class CloudImportInstructionsStep extends StatelessWidget {
  /// Creates step 2 for [provider].
  const CloudImportInstructionsStep({
    required this.provider,
    required this.onBack,
    required this.onNext,
    this.onOpenExportUrl,
    super.key,
  });

  /// The provider whose export instructions are displayed.
  final CloudImportProvider provider;

  /// Called when the user taps **Back**.
  final VoidCallback onBack;

  /// Called when the user taps **Next: Choose files**.
  final VoidCallback onNext;

  /// Called with [CloudImportProvider.exportUrl] when the link button is tapped.
  final ValueChanged<String>? onOpenExportUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final exportUrl = provider.exportUrl;
    final multiZipTip = provider.multiZipTip;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tokens.sidebar,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
              child: Icon(
                provider.icon,
                size: 22,
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(width: tokens.spacingMd),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Export from ${provider.title}',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: tokens.foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    provider.subtitle,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: tokens.spacingLg),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < provider.steps.length; i++) ...[
                  if (i > 0) SizedBox(height: tokens.spacingMd),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: tokens.sidebar,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: tokens.outline),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: tokens.foreground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      SizedBox(width: tokens.spacingSm),
                      Expanded(
                        child: Text(
                          provider.steps[i],
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: tokens.cardForeground,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (exportUrl != null) ...[
                  SizedBox(height: tokens.spacingLg),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      key: const ValueKey('cloud_import_open_export_url'),
                      onPressed: onOpenExportUrl == null
                          ? null
                          : () => onOpenExportUrl!(exportUrl),
                      icon: const Icon(QuarkIcons.open_in_new, size: 18),
                      label: Text(
                        provider.exportLinkLabel ?? 'Open export page',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (multiZipTip != null) ...[
          SizedBox(height: tokens.spacingMd),
          Container(
            key: const ValueKey('cloud_import_multi_zip_tip'),
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: tokens.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(color: tokens.warning),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(QuarkIcons.info_outline, size: 20, color: tokens.warning),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(
                    multiZipTip,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tokens.foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        SizedBox(height: tokens.spacingLg),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton(
              key: const ValueKey('cloud_import_back'),
              onPressed: onBack,
              child: const Text('Back'),
            ),
            FilledButton(
              key: const ValueKey('cloud_import_next_upload'),
              onPressed: onNext,
              child: const Text('Next: Choose files'),
            ),
          ],
        ),
      ],
    );
  }
}
