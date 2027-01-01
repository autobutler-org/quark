import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Inline reminder row inside `DataProtectionStatusCard` telling an admin
/// that the Backup Key has not been written down yet, with a button that
/// opens the confirmation prompt (#6086).
class BackupKeyReminderRow extends StatelessWidget {
  /// Creates the reminder row.
  const BackupKeyReminderRow({required this.onConfirm, super.key});

  /// Called when the admin taps the button to write down and confirm the key.
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return Container(
      key: const ValueKey('data_protection_backup_key_notice'),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(QuarkIcons.key, size: 18, color: tokens.warning),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  "Your Backup Key isn't written down yet.",
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.cardForeground,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spacingXs),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('data_protection_confirm_backup_key'),
              onPressed: onConfirm,
              child: const Text('Write down Backup Key'),
            ),
          ),
        ],
      ),
    );
  }
}
