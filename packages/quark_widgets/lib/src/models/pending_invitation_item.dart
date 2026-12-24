import 'package:flutter/foundation.dart';

/// One pending family-member invitation shown to admins in Settings > People
/// (#4450).
@immutable
class PendingInvitationItem {
  /// Creates a pending invitation row item.
  const PendingInvitationItem({
    required this.id,
    required this.username,
    required this.expiresLabel,
  });

  /// The invitation's database id, used to cancel it.
  final int id;

  /// The username reserved by the invitation.
  final String username;

  /// Plain-language expiry text, such as "Expires in 6 days".
  final String expiresLabel;
}
