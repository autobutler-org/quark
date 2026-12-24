import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/pending_invitation_item.dart';
import '../../theme/quark_tokens.dart';

/// One row of `PendingInvitationList`: the invited username, when it expires,
/// and a button to cancel it.
class PendingInvitationRow extends StatelessWidget {
  /// Creates a row for [invitation].
  const PendingInvitationRow({
    required this.invitation,
    this.isBusy = false,
    this.onCancel,
    super.key,
  });

  /// The pending invitation rendered on this row.
  final PendingInvitationItem invitation;

  /// Whether a cancel call is currently in flight for this row.
  final bool isBusy;

  /// Called when the admin taps Cancel. Null disables the button.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return Padding(
      key: ValueKey('pending_invitation_${invitation.id}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      child: Row(
        children: [
          Icon(QuarkIcons.person_add_outlined, color: tokens.mutedForeground),
          SizedBox(width: tokens.spacingMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  invitation.username,
                  style: theme.textTheme.bodyLarge,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  invitation.expiresLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.spacingSm),
          if (isBusy)
            const QuarkLoader(size: 20)
          else
            TextButton(
              key: ValueKey('pending_invitation_cancel_${invitation.id}'),
              onPressed: onCancel,
              child: const Text('Cancel'),
            ),
        ],
      ),
    );
  }
}
