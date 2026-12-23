import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Reminder inside [HouseholdSheetDialog] that passwords and recovery phrases
/// are never printed on the household sheet and that the recovery phrase goes
/// on separate paper in a sealed envelope (#5224).
class HouseholdSheetSecretsNotice extends StatelessWidget {
  /// Creates the secrets reminder.
  const HouseholdSheetSecretsNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final style = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: tokens.secondaryForeground);
    return Container(
      key: const ValueKey('household_sheet_secrets_notice'),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Icon(
            QuarkIcons.info_outline,
            size: 18,
            color: tokens.secondaryForeground,
          ),
          Expanded(
            child: Text(
              'Never write passwords or your recovery phrase on this sheet. '
              'Write your recovery phrase by hand on separate paper in a '
              'sealed envelope, and keep it apart from this sheet.',
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}
