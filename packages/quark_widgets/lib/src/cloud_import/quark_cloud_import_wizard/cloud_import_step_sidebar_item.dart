import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// One numbered step row inside `CloudImportStepSidebar` (#904).
class CloudImportStepSidebarItem extends StatelessWidget {
  /// Creates a step item for [index] with [label].
  const CloudImportStepSidebarItem({
    required this.index,
    required this.label,
    required this.isDone,
    required this.isCurrent,
    super.key,
  });

  /// Zero-based step index.
  final int index;

  /// Label displayed beside the step badge.
  final String label;

  /// Whether this step has completed.
  final bool isDone;

  /// Whether this step is currently active.
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    final badgeColor = isDone
        ? tokens.success
        : isCurrent
        ? tokens.primary
        : tokens.card;
    final badgeTextColor = isDone || isCurrent
        ? tokens.primaryForeground
        : tokens.secondaryForeground;
    final labelColor = isCurrent || isDone
        ? tokens.foreground
        : tokens.mutedForeground;

    return Semantics(
      label:
          'Step ${index + 1}: $label'
          '${isDone
              ? ', completed'
              : isCurrent
              ? ', current step'
              : ''}',
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: badgeColor,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: isDone
                    ? tokens.success
                    : isCurrent
                    ? tokens.primary
                    : tokens.outline,
              ),
            ),
            child: isDone
                ? Icon(QuarkIcons.check, size: 16, color: badgeTextColor)
                : Text(
                    '${index + 1}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: badgeTextColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: labelColor,
                fontWeight: isCurrent ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
