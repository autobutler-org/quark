import 'package:material_ui/material_ui.dart';

import '../../core/quark_tint_badge.dart';
import '../../models/custom_domain_verification_status.dart';
import '../../theme/quark_tokens.dart';

/// Verification status pill for [QuarkCustomDomainCard] (#1558).
///
/// Key: `custom_domain_badge_<status>`.
class CustomDomainBadge extends StatelessWidget {
  /// Creates a badge for [status].
  const CustomDomainBadge({required this.status, super.key});

  /// Current DNS verification status.
  final CustomDomainVerificationStatus status;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final (label, color) = switch (status) {
      CustomDomainVerificationStatus.verified => ('Verified', tokens.success),
      CustomDomainVerificationStatus.notPropagated => (
        'DNS not propagated yet',
        tokens.warning,
      ),
      CustomDomainVerificationStatus.mismatch => ('Mismatch', tokens.error),
      CustomDomainVerificationStatus.pendingTarget => (
        'Waiting for remote access',
        tokens.secondaryForeground,
      ),
      CustomDomainVerificationStatus.unconfigured => (
        'Not set',
        tokens.secondaryForeground,
      ),
    };
    return QuarkTintBadge(
      key: ValueKey('custom_domain_badge_${status.name}'),
      label: label,
      color: color,
      semanticLabel: 'Custom domain status: $label',
    );
  }
}
