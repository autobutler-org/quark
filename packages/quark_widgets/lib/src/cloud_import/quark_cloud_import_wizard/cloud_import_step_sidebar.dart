import 'package:material_ui/material_ui.dart';

import '../../models/cloud_import_step.dart';
import '../../theme/quark_tokens.dart';
import 'cloud_import_step_sidebar_item.dart';

/// Vertical step progress sidebar shown on wide screens beside the active
/// step of `QuarkCloudImportWizard` (#904).
class CloudImportStepSidebar extends StatelessWidget {
  /// Creates the step sidebar.
  const CloudImportStepSidebar({
    required this.steps,
    required this.currentIndex,
    required this.isCompleted,
    super.key,
  });

  /// Ordered step labels.
  final List<String> steps;

  /// Zero-based index of the active step.
  final int currentIndex;

  /// Whether the final step has completed successfully.
  final bool isCompleted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Container(
      key: const ValueKey('cloud_import_step_sidebar'),
      width: 240,
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Import steps',
            style: theme.textTheme.labelMedium?.copyWith(
              color: tokens.mutedForeground,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spacingMd),
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) SizedBox(height: tokens.spacingSm),
            CloudImportStepSidebarItem(
              index: i,
              label: i == CloudImportStep.progress.index && isCompleted
                  ? 'Done'
                  : steps[i],
              isDone: i < currentIndex || (i == currentIndex && isCompleted),
              isCurrent: i == currentIndex && !isCompleted,
            ),
          ],
        ],
      ),
    );
  }
}
