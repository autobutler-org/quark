import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/pending_invitation_item.dart';
import '../theme/quark_tokens.dart';
import 'pending_invitation_list/pending_invitation_row.dart';

/// Pending family-member invitations shown to admins in Settings > People
/// (#4450): one row per waiting invitation, with its expiry and a button to
/// cancel it.
///
/// Loading, error, and empty states are explicit inputs from the caller.
///
/// Key prefixes: `pending_invitation_<id>` on each row and
/// `pending_invitation_cancel_<id>` on its cancel button.
///
/// ```dart
/// PendingInvitationList(
///   invitations: controller.items,
///   busyIds: controller.busyIds,
///   onCancel: cancelInvitation,
/// );
/// ```
class PendingInvitationList extends StatelessWidget {
  /// Creates the list of [invitations].
  const PendingInvitationList({
    required this.invitations,
    this.isLoading = false,
    this.error,
    this.busyIds = const {},
    this.onCancel,
    super.key,
  });

  /// Pending invitations in display order.
  final List<PendingInvitationItem> invitations;

  /// Whether the list is still loading.
  final bool isLoading;

  /// Plain-language error message composed by the caller, or null.
  final String? error;

  /// Invitation ids with a cancel action currently in flight.
  final Set<int> busyIds;

  /// Called with the id of the invitation to cancel.
  final ValueChanged<int>? onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onCancel = this.onCancel;

    if (isLoading) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: const Center(child: QuarkLoader()),
      );
    }
    if (error != null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.spacingMd),
        child: Text(error, style: TextStyle(color: tokens.error)),
      );
    }
    if (invitations.isEmpty) {
      return const EmptyStateWidget(
        icon: QuarkIcons.person_add_outlined,
        headline: 'No pending invitations',
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < invitations.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          PendingInvitationRow(
            invitation: invitations[i],
            isBusy: busyIds.contains(invitations[i].id),
            onCancel: onCancel == null
                ? null
                : () => onCancel(invitations[i].id),
          ),
        ],
      ],
    );
  }
}
