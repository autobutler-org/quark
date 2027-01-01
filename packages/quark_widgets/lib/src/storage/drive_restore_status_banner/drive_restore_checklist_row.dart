import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// One post-restore checklist step rendered inside
/// `DriveRestoreStatusBanner` (#6086): a checkbox to tick the step off, its
/// plain-language title and explanation, and a link button opening the right
/// screen.
class DriveRestoreChecklistRow extends StatelessWidget {
  /// Creates a row for one post-restore checklist step.
  const DriveRestoreChecklistRow({
    required this.stepKey,
    required this.title,
    required this.description,
    required this.actionLabel,
    required this.checked,
    this.onToggle,
    this.onOpen,
    super.key,
  });

  /// Stable suffix for widget keys (`backups`, `sign_in`, `remote_access`,
  /// `backup_key`).
  final String stepKey;

  /// Short step heading.
  final String title;

  /// Plain-language explanation of what to do and why.
  final String description;

  /// Label for the button that opens the step's screen or prompt.
  final String actionLabel;

  /// Whether this step has been ticked off.
  final bool checked;

  /// Called when the checkbox is tapped. Null disables toggling.
  final VoidCallback? onToggle;

  /// Called when the step's action button is tapped. Null hides the button.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.w600,
      decoration: checked ? TextDecoration.lineThrough : null,
      color: checked ? tokens.mutedForeground : tokens.cardForeground,
    );
    final bodyStyle = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );

    return Container(
      key: ValueKey('drive_restore_checklist_$stepKey'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            key: ValueKey('drive_restore_checklist_check_$stepKey'),
            value: checked,
            onChanged: onToggle == null ? null : (_) => onToggle!(),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(height: tokens.spacingXs),
                Text(title, style: titleStyle),
                SizedBox(height: tokens.spacingXs / 2),
                Text(description, style: bodyStyle),
                if (onOpen != null) ...[
                  SizedBox(height: tokens.spacingXs),
                  TextButton.icon(
                    key: ValueKey('drive_restore_checklist_open_$stepKey'),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                        vertical: tokens.spacingXs,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onOpen,
                    icon: const Icon(QuarkIcons.chevron_right, size: 16),
                    iconAlignment: IconAlignment.end,
                    label: Text(actionLabel),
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
