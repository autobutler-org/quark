import 'package:material_ui/material_ui.dart';

import '../../core/copy_button.dart';
import '../../models/feature_status_item.dart';
import '../../theme/quark_tokens.dart';

/// A deduplicated remediation card for one failing check, naming every feature
/// it unlocks and providing a copyable command when available.
class FeatureFixCard extends StatelessWidget {
  /// Creates a fix card for [check] and the [unlockedFeatures] it enables.
  const FeatureFixCard({
    required this.check,
    required this.unlockedFeatures,
    this.onCopyCommand,
    this.clipboardUnavailableReason,
    super.key,
  });

  /// The failing check carrying the remediation instructions.
  final FeatureCheckItem check;

  /// Plain-English names of the features unlocked by resolving [check].
  final List<String> unlockedFeatures;

  /// Copies the fix command to the clipboard. When null, no copy button is shown.
  final Future<void> Function(String command)? onCopyCommand;

  /// Why copying is currently unavailable, forwarded to [CopyButton].
  final String? clipboardUnavailableReason;

  String _unlocksSentence() {
    if (unlockedFeatures.length == 1) {
      return 'Unlocks ${unlockedFeatures.first}';
    }
    return 'Unlocks ${unlockedFeatures.length} features: '
        '${unlockedFeatures.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final fix = check.fix;
    if (fix == null) return const SizedBox.shrink();

    final command = fix.command;
    final hasCommand = command != null && command.isNotEmpty;
    final copyHandler = onCopyCommand;

    return Container(
      key: ValueKey('feature_fix_${check.id}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fix.summary,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.cardForeground,
            ),
          ),
          if (unlockedFeatures.isNotEmpty) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              _unlocksSentence(),
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ],
          if (hasCommand) ...[
            SizedBox(height: tokens.spacingSm),
            Container(
              padding: EdgeInsets.only(
                left: tokens.spacingSm,
                right: copyHandler == null ? tokens.spacingSm : 0,
                top: copyHandler == null ? tokens.spacingSm : 0,
                bottom: copyHandler == null ? tokens.spacingSm : 0,
              ),
              decoration: BoxDecoration(
                color: tokens.input,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                border: Border.all(color: tokens.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
                      child: Text(
                        command,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          color: tokens.cardForeground,
                        ),
                      ),
                    ),
                  ),
                  if (copyHandler != null)
                    CopyButton(
                      key: ValueKey('feature_fix_copy_${check.id}'),
                      text: command,
                      onCopy: copyHandler,
                      unavailableReason: clipboardUnavailableReason,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
