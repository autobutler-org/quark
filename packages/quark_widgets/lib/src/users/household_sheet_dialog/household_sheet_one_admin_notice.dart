import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Callout shown inside [HouseholdSheetDialog] when the Quark has only one
/// admin (#5224), linking the admin to name a second trusted adult.
class HouseholdSheetOneAdminNotice extends StatelessWidget {
  /// Creates the one-admin callout.
  const HouseholdSheetOneAdminNotice({
    required this.onNameSecondAdult,
    this.disabled = false,
    super.key,
  });

  /// Called when the admin taps **Name a second adult**.
  final VoidCallback? onNameSecondAdult;

  /// Disables the button while printing is in progress.
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Container(
      key: const ValueKey('household_sheet_one_admin_notice'),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingSm,
            children: [
              Icon(QuarkIcons.shield_outlined, size: 18, color: tokens.warning),
              Expanded(
                child: Text(
                  "You're the only admin right now. Naming a second trusted "
                  'adult lets someone else look after this Quark if you '
                  "can't.",
                  style: textTheme.bodySmall?.copyWith(
                    color: tokens.foreground,
                  ),
                ),
              ),
            ],
          ),
          if (onNameSecondAdult != null) ...[
            SizedBox(height: tokens.spacingXs),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('household_sheet_name_second_adult'),
                onPressed: disabled ? null : onNameSecondAdult,
                child: const Text('Name a second adult'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
